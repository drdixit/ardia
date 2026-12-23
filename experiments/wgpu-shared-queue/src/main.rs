use raw_window_handle as rwh;
use std::num::NonZeroU32;
use std::panic::{AssertUnwindSafe, catch_unwind};
use std::ptr::NonNull;
use std::sync::atomic::{AtomicU32, Ordering::SeqCst};
use std::sync::{Arc, Mutex, mpsc};
use std::thread;
use std::time::{Duration, Instant};
use x11rb::connection::Connection;
use x11rb::protocol::xproto::{ConnectionExt, CreateWindowAux, WindowClass};
use x11rb::xcb_ffi::XCBConnection;

const WIDTH: u32 = 1400;
const HEIGHT: u32 = 900;
const ATLAS: u32 = 1024;
const TILE: u32 = 256;

#[derive(Debug)]
struct Display(*mut std::ffi::c_void, i32);
unsafe impl Send for Display {}
unsafe impl Sync for Display {}
impl rwh::HasDisplayHandle for Display {
    fn display_handle(&self) -> Result<rwh::DisplayHandle<'_>, rwh::HandleError> {
        let handle = rwh::XcbDisplayHandle::new(NonNull::new(self.0), self.1);
        Ok(unsafe { rwh::DisplayHandle::borrow_raw(handle.into()) })
    }
}

struct Window {
    surface: wgpu::Surface<'static>,
    config: wgpu::SurfaceConfiguration,
}

struct Gpu {
    device: wgpu::Device,
    queue: wgpu::Queue,
    format: wgpu::TextureFormat,
    layout: wgpu::BindGroupLayout,
    windows: Vec<Window>,
    offscreen: bool,
}

struct Scene {
    pipelines: Vec<wgpu::RenderPipeline>,
    atlas: wgpu::Texture,
    globals: wgpu::Buffer,
    bindings: wgpu::BindGroup,
}

enum Target {
    Window(wgpu::SurfaceTexture),
    Offscreen(wgpu::Texture),
}

fn ms(duration: Duration) -> f64 {
    duration.as_secs_f64() * 1000.0
}

fn env_number(name: &str, fallback: u32) -> u32 {
    std::env::var(name)
        .ok()
        .and_then(|v| v.parse().ok())
        .unwrap_or(fallback)
}

fn open_gpu(connection: &XCBConnection, screen: usize) -> Gpu {
    let offscreen = std::env::var("OFFSCREEN").is_ok_and(|v| v == "1");
    let backends = match std::env::var("BACKEND").as_deref() {
        Ok("gl") => wgpu::Backends::GL,
        _ => wgpu::Backends::VULKAN,
    };
    let root = &connection.setup().roots[screen];
    let ids: Vec<u32> = (0..2)
        .map(|_| {
            let id = connection.generate_id().unwrap();
            let aux = CreateWindowAux::new()
                .background_pixel(0)
                .override_redirect(1);
            connection
                .create_window(
                    root.root_depth,
                    id,
                    root.root,
                    0,
                    0,
                    WIDTH as u16,
                    HEIGHT as u16,
                    0,
                    WindowClass::INPUT_OUTPUT,
                    root.root_visual,
                    &aux,
                )
                .unwrap();
            connection.map_window(id).unwrap();
            id
        })
        .collect();
    connection.flush().unwrap();
    let raw = connection.get_raw_xcb_connection();
    let mut descriptor =
        wgpu::InstanceDescriptor::new_with_display_handle(Box::new(Display(raw, screen as i32)));
    descriptor.backends = backends;
    descriptor.flags = wgpu::InstanceFlags::empty();
    let instance = wgpu::Instance::new(descriptor);
    let surfaces: Vec<wgpu::Surface<'static>> = ids
        .iter()
        .map(|id| {
            let mut handle = rwh::XcbWindowHandle::new(NonZeroU32::new(*id).unwrap());
            handle.visual_id = NonZeroU32::new(root.root_visual);
            unsafe {
                instance.create_surface_unsafe(wgpu::SurfaceTargetUnsafe::RawHandle {
                    raw_display_handle: Some(
                        rwh::XcbDisplayHandle::new(NonNull::new(raw), screen as i32).into(),
                    ),
                    raw_window_handle: handle.into(),
                })
            }
            .unwrap()
        })
        .collect();
    let adapter = pollster::block_on(instance.enumerate_adapters(backends))
        .into_iter()
        .inspect(|adapter| {
            println!(
                "FOUND {} {}",
                adapter.get_info().name,
                adapter.get_info().driver
            )
        })
        .find(|adapter| {
            let wanted = std::env::var("ADAPTER").unwrap_or_default();
            adapter.get_info().driver.contains(&wanted)
                && (offscreen || adapter.is_surface_supported(&surfaces[0]))
        })
        .expect("no adapter for the window");
    let info = adapter.get_info();
    println!(
        "ADAPTER {} {:?} {:?} {} {}",
        info.name, info.backend, info.device_type, info.driver, info.driver_info
    );
    let (device, queue) = pollster::block_on(adapter.request_device(&wgpu::DeviceDescriptor {
        required_limits: wgpu::Limits::downlevel_defaults().using_resolution(adapter.limits()),
        ..Default::default()
    }))
    .unwrap();
    let windows: Vec<Window> = surfaces
        .into_iter()
        .filter(|_| !offscreen)
        .map(|surface| {
            let mut config = surface.get_default_config(&adapter, WIDTH, HEIGHT).unwrap();
            let modes = surface.get_capabilities(&adapter).present_modes;
            config.present_mode = if modes.contains(&wgpu::PresentMode::Mailbox) {
                wgpu::PresentMode::Mailbox
            } else {
                wgpu::PresentMode::Fifo
            };
            config.desired_maximum_frame_latency = 2;
            surface.configure(&device, &config);
            Window { surface, config }
        })
        .collect();
    if let Some(window) = windows.first() {
        println!(
            "SURFACE {:?} {:?}",
            window.config.format, window.config.present_mode
        );
    }
    let layout = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
        label: None,
        entries: &[
            wgpu::BindGroupLayoutEntry {
                binding: 0,
                visibility: wgpu::ShaderStages::FRAGMENT,
                ty: wgpu::BindingType::Buffer {
                    ty: wgpu::BufferBindingType::Uniform,
                    has_dynamic_offset: false,
                    min_binding_size: None,
                },
                count: None,
            },
            wgpu::BindGroupLayoutEntry {
                binding: 1,
                visibility: wgpu::ShaderStages::FRAGMENT,
                ty: wgpu::BindingType::Texture {
                    sample_type: wgpu::TextureSampleType::Float { filterable: true },
                    view_dimension: wgpu::TextureViewDimension::D2,
                    multisampled: false,
                },
                count: None,
            },
        ],
    });
    Gpu {
        format: windows
            .first()
            .map_or(wgpu::TextureFormat::Bgra8UnormSrgb, |window| {
                window.config.format
            }),
        device,
        queue,
        layout,
        windows,
        offscreen,
    }
}

impl Gpu {
    fn texture(&self, size: u32, usage: wgpu::TextureUsages) -> wgpu::Texture {
        self.device.create_texture(&wgpu::TextureDescriptor {
            label: None,
            size: wgpu::Extent3d {
                width: size,
                height: size,
                depth_or_array_layers: 1,
            },
            mip_level_count: 1,
            sample_count: 1,
            dimension: wgpu::TextureDimension::D2,
            format: wgpu::TextureFormat::Rgba8Unorm,
            usage,
            view_formats: &[],
        })
    }

    fn atlas(&self) -> wgpu::Texture {
        self.texture(
            ATLAS,
            wgpu::TextureUsages::TEXTURE_BINDING | wgpu::TextureUsages::COPY_DST,
        )
    }

    fn buffer(&self) -> wgpu::Buffer {
        self.device.create_buffer(&wgpu::BufferDescriptor {
            label: None,
            size: 256,
            usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        })
    }

    fn bind(&self, globals: &wgpu::Buffer, atlas: &wgpu::Texture) -> wgpu::BindGroup {
        self.device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: None,
            layout: &self.layout,
            entries: &[
                wgpu::BindGroupEntry {
                    binding: 0,
                    resource: globals.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 1,
                    resource: wgpu::BindingResource::TextureView(
                        &atlas.create_view(&Default::default()),
                    ),
                },
            ],
        })
    }

    fn pipeline(
        &self,
        seed: u32,
        rounds: u32,
        format: wgpu::TextureFormat,
    ) -> wgpu::RenderPipeline {
        let source = format!(
            "struct Globals {{ shift: vec4f }}
            @group(0) @binding(0) var<uniform> globals: Globals;
            @group(0) @binding(1) var atlas: texture_2d<f32>;
            @vertex fn vs(@builtin(vertex_index) i: u32) -> @builtin(position) vec4f {{
                return vec4f(f32((i << 1u) & 2u) * 2.0 - 1.0, f32(i & 2u) * 2.0 - 1.0, 0.0, 1.0);
            }}
            @fragment fn fs(@builtin(position) p: vec4f) -> @location(0) vec4f {{
                var v = p.xy * 0.001 + globals.shift.xy + {seed}.0 * 0.013;
                for (var k = 0; k < {rounds}; k++) {{
                    v = vec2f(sin(v.y * 1.3 + f32(k)), cos(v.x * 1.7 + {seed}.0 * 0.5));
                }}
                let texel = textureLoad(atlas, vec2i(p.xy) % {ATLAS}, 0);
                return vec4f(v * 0.5 + 0.5, texel.x, 0.3);
            }}"
        );
        let module = self
            .device
            .create_shader_module(wgpu::ShaderModuleDescriptor {
                label: None,
                source: wgpu::ShaderSource::Wgsl(source.into()),
            });
        let layout = self
            .device
            .create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
                label: None,
                bind_group_layouts: &[Some(&self.layout)],
                immediate_size: 0,
            });
        self.device
            .create_render_pipeline(&wgpu::RenderPipelineDescriptor {
                label: None,
                layout: Some(&layout),
                vertex: wgpu::VertexState {
                    module: &module,
                    entry_point: Some("vs"),
                    compilation_options: Default::default(),
                    buffers: &[],
                },
                primitive: Default::default(),
                depth_stencil: None,
                multisample: Default::default(),
                fragment: Some(wgpu::FragmentState {
                    module: &module,
                    entry_point: Some("fs"),
                    compilation_options: Default::default(),
                    targets: &[Some(wgpu::ColorTargetState {
                        format,
                        blend: Some(wgpu::BlendState::ALPHA_BLENDING),
                        write_mask: wgpu::ColorWrites::ALL,
                    })],
                }),
                multiview_mask: None,
                cache: None,
            })
    }

    fn scene(&self, count: u32, rounds: u32) -> Scene {
        static SEED: AtomicU32 = AtomicU32::new(1);
        let pipelines = (0..count)
            .map(|_| self.pipeline(SEED.fetch_add(1, SeqCst), rounds, self.format))
            .collect();
        let (atlas, globals) = (self.atlas(), self.buffer());
        let bindings = self.bind(&globals, &atlas);
        Scene {
            pipelines,
            atlas,
            globals,
            bindings,
        }
    }

    fn upload(&self, scene: &Scene, pixels: &[u8]) {
        self.write_atlas(&scene.atlas, pixels);
        self.queue.write_buffer(&scene.globals, 0, &[0; 16]);
    }

    fn write_atlas(&self, atlas: &wgpu::Texture, pixels: &[u8]) {
        self.queue.write_texture(
            atlas.as_image_copy(),
            pixels,
            wgpu::TexelCopyBufferLayout {
                offset: 0,
                bytes_per_row: Some(TILE * 4),
                rows_per_image: None,
            },
            wgpu::Extent3d {
                width: TILE,
                height: TILE,
                depth_or_array_layers: 1,
            },
        );
    }

    fn acquire(&self, window: usize) -> Target {
        if self.offscreen {
            return Target::Offscreen(self.device.create_texture(&wgpu::TextureDescriptor {
                label: None,
                size: wgpu::Extent3d {
                    width: WIDTH,
                    height: HEIGHT,
                    depth_or_array_layers: 1,
                },
                mip_level_count: 1,
                sample_count: 1,
                dimension: wgpu::TextureDimension::D2,
                format: self.format,
                usage: wgpu::TextureUsages::RENDER_ATTACHMENT,
                view_formats: &[],
            }));
        }
        match self.windows[window].surface.get_current_texture() {
            wgpu::CurrentSurfaceTexture::Success(frame)
            | wgpu::CurrentSurfaceTexture::Suboptimal(frame) => Target::Window(frame),
            _ => panic!("no surface texture"),
        }
    }

    fn encode(&self, scene: &Scene, target: &Target) -> wgpu::CommandBuffer {
        let view = match target {
            Target::Window(frame) => frame.texture.create_view(&Default::default()),
            Target::Offscreen(texture) => texture.create_view(&Default::default()),
        };
        self.encode_into(&scene.pipelines, &scene.bindings, &view)
    }

    fn encode_into(
        &self,
        pipelines: &[wgpu::RenderPipeline],
        bindings: &wgpu::BindGroup,
        view: &wgpu::TextureView,
    ) -> wgpu::CommandBuffer {
        let mut encoder = self.device.create_command_encoder(&Default::default());
        {
            let mut pass = encoder.begin_render_pass(&wgpu::RenderPassDescriptor {
                color_attachments: &[Some(wgpu::RenderPassColorAttachment {
                    view,
                    depth_slice: None,
                    resolve_target: None,
                    ops: wgpu::Operations {
                        load: wgpu::LoadOp::Clear(wgpu::Color::BLACK),
                        store: wgpu::StoreOp::Store,
                    },
                })],
                ..Default::default()
            });
            pass.set_bind_group(0, bindings, &[]);
            for pipeline in pipelines {
                pass.set_pipeline(pipeline);
                pass.draw(0..3, 0..1);
            }
        }
        encoder.finish()
    }

    fn present(&self, target: Target) {
        match target {
            Target::Window(frame) => self.queue.present(frame),
            Target::Offscreen(_) => {
                while !self
                    .device
                    .poll(wgpu::PollType::Poll)
                    .unwrap()
                    .is_queue_empty()
                {
                    thread::sleep(Duration::from_millis(1));
                }
            }
        }
    }

    fn settle(&self) {
        self.device
            .poll(wgpu::PollType::wait_indefinitely())
            .unwrap();
    }

    fn calibrate(&self, count: u32, target_ms: f64) -> u32 {
        let time = |rounds: u32| {
            let scene = self.scene(count, rounds);
            let mut last = 0.0;
            for _ in 0..3 {
                let target = self.acquire(0);
                let commands = self.encode(&scene, &target);
                let start = Instant::now();
                self.queue.submit([commands]);
                self.present(target);
                self.settle();
                last = ms(start.elapsed());
            }
            last
        };
        let (few, many) = (time(4), time(24));
        let per_round = ((many - few) / 20.0).max(0.01);
        let rounds = (4.0 + (target_ms - few) / per_round).clamp(1.0, 4000.0) as u32;
        println!(
            "CALIBRATE {count} pipelines: 4 rounds {few:.0} ms, 24 rounds {many:.0} ms, {rounds} rounds for {target_ms:.0} ms"
        );
        rounds
    }
}

const OPS: &[&str] = &[
    "control_free",
    "control_waits",
    "write_buffer",
    "write_texture",
    "submit_empty",
    "submit_small",
    "record_commands",
    "create_texture",
    "create_texture_without_view",
    "create_view",
    "create_buffer",
    "create_bind_group",
    "create_pipeline",
    "drop_texture",
    "destroy_texture",
    "drop_pipeline",
    "poll",
    "acquire_other_window",
    "configure_other_window",
];

fn prepare(op: &str, gpu: &Arc<Gpu>, held: &Arc<Mutex<()>>, trial: u32) -> Box<dyn FnOnce()> {
    let own = Arc::clone(gpu);
    let pixels = vec![trial as u8; (TILE * TILE * 4) as usize];
    let small = || gpu.texture(64, wgpu::TextureUsages::RENDER_ATTACHMENT);
    let one = || {
        (
            vec![gpu.pipeline(1_000_000 + trial, 1, wgpu::TextureFormat::Rgba8Unorm)],
            gpu.bind(&gpu.buffer(), &gpu.atlas()),
            small(),
        )
    };
    match op {
        "control_free" => Box::new(|| {}),
        "control_waits" => {
            let held = Arc::clone(held);
            Box::new(move || drop(held.lock().unwrap()))
        }
        "write_buffer" => {
            let buffer = gpu.buffer();
            Box::new(move || own.queue.write_buffer(&buffer, 0, &[1; 16]))
        }
        "write_texture" => {
            let atlas = gpu.atlas();
            Box::new(move || own.write_atlas(&atlas, &pixels))
        }
        "submit_empty" => Box::new(move || {
            own.queue.submit([]);
        }),
        "submit_small" => {
            let (pipelines, bindings, target) = one();
            let commands = gpu.encode_into(
                &pipelines,
                &bindings,
                &target.create_view(&Default::default()),
            );
            Box::new(move || {
                own.queue.submit([commands]);
            })
        }
        "record_commands" => {
            let (pipelines, bindings, target) = one();
            Box::new(move || {
                std::mem::forget(own.encode_into(
                    &pipelines,
                    &bindings,
                    &target.create_view(&Default::default()),
                ))
            })
        }
        "create_texture" => Box::new(move || {
            let atlas = own.atlas();
            let view = atlas.create_view(&Default::default());
            std::mem::forget((atlas, view));
        }),
        "create_texture_without_view" => Box::new(move || std::mem::forget(own.atlas())),
        "create_view" => {
            let atlas = gpu.atlas();
            Box::new(move || std::mem::forget(atlas.create_view(&Default::default())))
        }
        "create_buffer" => Box::new(move || std::mem::forget(own.buffer())),
        "create_bind_group" => {
            let (globals, atlas) = (gpu.buffer(), gpu.atlas());
            Box::new(move || std::mem::forget(own.bind(&globals, &atlas)))
        }
        "create_pipeline" => Box::new(move || {
            std::mem::forget(own.pipeline(2_000_000 + trial, 1, wgpu::TextureFormat::Rgba8Unorm))
        }),
        "drop_texture" | "destroy_texture" => {
            let atlas = gpu.atlas();
            let bindings = gpu.bind(&gpu.buffer(), &atlas);
            gpu.write_atlas(&atlas, &pixels);
            let pipelines = [gpu.pipeline(3_000_000 + trial, 1, wgpu::TextureFormat::Rgba8Unorm)];
            gpu.queue.submit([gpu.encode_into(
                &pipelines,
                &bindings,
                &small().create_view(&Default::default()),
            )]);
            gpu.settle();
            let destroy = op == "destroy_texture";
            Box::new(move || {
                if destroy {
                    atlas.destroy();
                }
                drop(bindings);
                drop(atlas);
            })
        }
        "drop_pipeline" => {
            let pipeline = gpu.pipeline(4_000_000 + trial, 1, wgpu::TextureFormat::Rgba8Unorm);
            Box::new(move || drop(pipeline))
        }
        "poll" => Box::new(move || {
            own.device.poll(wgpu::PollType::Poll).unwrap();
        }),
        "acquire_other_window" => Box::new(move || drop(own.acquire(1))),
        "configure_other_window" => Box::new(move || {
            own.windows[1]
                .surface
                .configure(&own.device, &own.windows[1].config)
        }),
        _ => unreachable!(),
    }
}

fn probe(gpu: Arc<Gpu>, name: &str) {
    let count = env_number("PIPELINES", 16);
    let rounds = gpu.calibrate(count, env_number("FRAME_MS", 500) as f64);
    let repeats = env_number("REPEATS", 5);
    let wanted = std::env::var("OPS").unwrap_or_default();
    let ops: Vec<&str> = OPS
        .iter()
        .copied()
        .filter(|op| wanted.is_empty() || wanted.split(',').any(|w| w == *op))
        .filter(|op| !(gpu.offscreen && op.ends_with("other_window")))
        .collect();
    let mut trial = 0;
    for (target, phase_name) in [(1, "submit"), (2, "present")] {
        let mut lengths = Vec::new();
        for op in &ops {
            let mut seen = Vec::new();
            for _ in 0..repeats {
                trial += 1;
                let phase = Arc::new(AtomicU32::new(0));
                let held = Arc::new(Mutex::new(()));
                let action = prepare(op, &gpu, &held, trial);
                let scene = gpu.scene(count, rounds);
                gpu.settle();
                let worker = {
                    let (gpu, phase, held) =
                        (Arc::clone(&gpu), Arc::clone(&phase), Arc::clone(&held));
                    thread::spawn(move || {
                        let frame = gpu.acquire(0);
                        let commands = gpu.encode(&scene, &frame);
                        let guard = (target == 1).then(|| held.lock().unwrap());
                        let submit = Instant::now();
                        phase.store(1, SeqCst);
                        gpu.queue.submit([commands]);
                        phase.store(2, SeqCst);
                        let present = Instant::now();
                        drop(guard);
                        let guard = (target == 2).then(|| held.lock().unwrap());
                        gpu.present(frame);
                        phase.store(3, SeqCst);
                        let end = Instant::now();
                        drop(guard);
                        gpu.settle();
                        (submit, present, end)
                    })
                };
                while phase.load(SeqCst) < target {
                    thread::sleep(Duration::from_micros(200));
                }
                thread::sleep(Duration::from_millis(5));
                let in_time = phase.load(SeqCst) == target;
                let start = Instant::now();
                let outcome = catch_unwind(AssertUnwindSafe(action));
                let took = start.elapsed();
                let result = worker.join();
                let Ok((submit, present, end)) = result else {
                    println!("PANIC {name} {phase_name} {op}: the worker panicked");
                    continue;
                };
                let (from, to) = if target == 1 {
                    (submit, present)
                } else {
                    (present, end)
                };
                lengths.push(ms(to - from));
                let left = ms(to.saturating_duration_since(start));
                if outcome.is_err() {
                    println!(
                        "PANIC {name} {phase_name} {op}: main panicked after {:.0} ms",
                        ms(took)
                    );
                }
                if in_time {
                    seen.push((ms(took) > left * 0.5, ms(took), left));
                }
            }
            if seen.is_empty() && *op == "control_free" {
                println!("SHORT {name} {phase_name}: over before anything else could start");
                break;
            }
            let waited = seen.iter().filter(|s| s.0).count();
            let longest = seen.iter().map(|s| s.1).fold(0.0, f64::max);
            let detail: Vec<String> = seen
                .iter()
                .map(|s| format!("{:.1}/{:.0}", s.1, s.2))
                .collect();
            println!(
                "OP {name} {phase_name} {op} waited={waited} of={} longest_ms={longest:.1} took/left={}",
                seen.len(),
                detail.join(",")
            );
        }
        lengths.sort_by(f64::total_cmp);
        println!(
            "PHASE {name} {phase_name} median_ms={:.1} min={:.1} max={:.1}",
            lengths[lengths.len() / 2],
            lengths[0],
            lengths[lengths.len() - 1]
        );
    }
}

enum Work {
    Finished(usize, wgpu::CommandBuffer, Target),
    Whole(usize, Vec<u8>),
}

fn ui_loop(gpu: Arc<Gpu>, name: &str) {
    let count = env_number("PIPELINES", 16);
    let rounds = gpu.calibrate(count, env_number("FRAME_MS", 150) as f64);
    let seconds = env_number("SECONDS", 4) as u64;
    for round in 0..env_number("REPEATS", 5) {
        for windows in [1usize, 2] {
            let mut designs = vec![
                "today",
                "hand_over_frame",
                "worker_does_all",
                "worker_does_all_main_makes_textures",
            ];
            let turn = round as usize % designs.len();
            designs.rotate_left(turn);
            for design in designs {
                let scenes: Arc<Vec<Scene>> =
                    Arc::new((0..windows).map(|_| gpu.scene(count, rounds)).collect());
                gpu.settle();
                let (done_tx, done_rx) = mpsc::channel::<usize>();
                let (work_tx, work_rx) = mpsc::channel::<Work>();
                let worker = {
                    let (gpu, scenes) = (Arc::clone(&gpu), Arc::clone(&scenes));
                    thread::spawn(move || {
                        for work in work_rx {
                            let window = match work {
                                Work::Finished(window, commands, target) => {
                                    gpu.queue.submit([commands]);
                                    gpu.present(target);
                                    window
                                }
                                Work::Whole(window, pixels) => {
                                    gpu.upload(&scenes[window], &pixels);
                                    let target = gpu.acquire(window);
                                    let commands = gpu.encode(&scenes[window], &target);
                                    gpu.queue.submit([commands]);
                                    gpu.present(target);
                                    window
                                }
                            };
                            if done_tx.send(window).is_err() {
                                break;
                            }
                        }
                    })
                };
                let begin = Instant::now();
                let mut started: Vec<Option<Instant>> = vec![None; windows];
                let (mut turns, mut frames, mut first, mut frame_times) =
                    (Vec::new(), 0u32, None, Vec::new());
                let mut pictures = Vec::new();
                while begin.elapsed() < Duration::from_secs(seconds) {
                    let turn = Instant::now();
                    while let Ok(window) = done_rx.try_recv() {
                        let took = ms(started[window].take().unwrap().elapsed());
                        first.get_or_insert(ms(begin.elapsed()));
                        frame_times.push(took);
                        frames += 1;
                    }
                    for window in 0..windows {
                        if started[window].is_some() {
                            continue;
                        }
                        let pixels = vec![frames as u8; (TILE * TILE * 4) as usize];
                        let start = Instant::now();
                        match design {
                            "today" => {
                                gpu.upload(&scenes[window], &pixels);
                                let target = gpu.acquire(window);
                                let commands = gpu.encode(&scenes[window], &target);
                                gpu.queue.submit([commands]);
                                gpu.present(target);
                                first.get_or_insert(ms(begin.elapsed()));
                                frame_times.push(ms(start.elapsed()));
                                frames += 1;
                            }
                            "hand_over_frame" => {
                                gpu.upload(&scenes[window], &pixels);
                                let target = gpu.acquire(window);
                                let commands = gpu.encode(&scenes[window], &target);
                                started[window] = Some(start);
                                work_tx
                                    .send(Work::Finished(window, commands, target))
                                    .unwrap();
                            }
                            _ => {
                                started[window] = Some(start);
                                work_tx.send(Work::Whole(window, pixels)).unwrap();
                            }
                        }
                    }
                    if design.ends_with("textures") {
                        let atlas = gpu.atlas();
                        let view = atlas.create_view(&Default::default());
                        pictures.push((atlas, view));
                        if pictures.len() > 8 {
                            pictures.remove(0);
                        }
                    }
                    turns.push(ms(turn.elapsed()));
                    thread::sleep(Duration::from_millis(4));
                }
                drop(work_tx);
                drop(done_rx);
                worker.join().unwrap();
                gpu.settle();
                let total: f64 = turns.iter().sum();
                let long = turns.iter().filter(|t| **t > 16.0).count();
                turns.sort_by(f64::total_cmp);
                frame_times.sort_by(f64::total_cmp);
                println!(
                    "LOOP {name} windows={windows} {design} longest_turn_ms={:.1} busy_share={:.3} turns_over_16ms={long} turns={} frames={frames} first_frame_ms={:.0} frame_median_ms={:.0}",
                    turns[turns.len() - 1],
                    total / (seconds as f64 * 1000.0),
                    turns.len(),
                    first.unwrap_or(-1.0),
                    frame_times
                        .get(frame_times.len() / 2)
                        .copied()
                        .unwrap_or(-1.0),
                );
            }
        }
    }
}

fn main() {
    let (connection, screen) = XCBConnection::connect(None).unwrap();
    let gpu = Arc::new(open_gpu(&connection, screen));
    let name = std::env::var("NAME").unwrap_or_else(|_| "unnamed".into());
    match std::env::args().nth(1).as_deref() {
        Some("probe") => probe(Arc::clone(&gpu), &name),
        Some("loop") => ui_loop(Arc::clone(&gpu), &name),
        _ => panic!("say probe or loop"),
    }
    println!("DONE {name}");
    std::process::exit(0);
}

#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
export CARGO_TARGET_DIR="${RUNNER_TEMP:?}/wgpu-shared-queue"
sudo apt-get install -y -qq xvfb libvulkan1 mesa-vulkan-drivers libegl1 libgl1-mesa-dri libxcb1-dev > /tmp/apt.log 2>&1 || { tail -20 /tmp/apt.log; exit 1; }
grep -m1 'model name' /proc/cpuinfo; nproc
dpkg-query -W mesa-vulkan-drivers
cargo build --release
bin="$CARGO_TARGET_DIR/release/wgpu-shared-queue"
export MESA_SHADER_CACHE_DISABLE=1
go() { local name=$1 limit=$2 mode=$3; shift 3; echo "START $name"; timeout "$limit" xvfb-run -a -s '-screen 0 1600x1000x24' env NAME="$name" "$@" "$bin" "$mode" 2>&1 || echo "ENDED $name with $?"; }
case "${PART:?}" in
  probes)
    go vulkan 900 probe REPEATS=4
    go driver-alone 900 probe OFFSCREEN=1 REPEATS=4
    ;;
  venus)
    sudo apt-get install -y -qq virgl-server vulkan-tools > /tmp/virgl.log 2>&1 || { tail -5 /tmp/virgl.log; exit 0; }
    ls /usr/share/vulkan/icd.d
    server=$(command -v virgl_test_server)
    "$server" --help 2>&1 | head -30 || true
    icd=$(ls /usr/share/vulkan/icd.d/virtio_icd*.json | head -1)
    lvp=$(ls /usr/share/vulkan/icd.d/lvp_icd*.json | head -1)
    VK_DRIVER_FILES=$lvp "$server" --venus --use-egl-surfaceless > /tmp/vtest.log 2>&1 &
    sleep 3
    VN_DEBUG=vtest VK_DRIVER_FILES=$icd timeout 60 vulkaninfo --summary 2>&1 | tail -25 || true
    go card-stand-in 900 probe OFFSCREEN=1 REPEATS=4 VN_DEBUG=vtest VK_DRIVER_FILES="$icd"
    tail -20 /tmp/vtest.log
    ;;
  loops)
    go vulkan-loop 900 loop
    go gl-loop 900 loop BACKEND=gl
    ;;
  gl)
    go gl 900 probe BACKEND=gl REPEATS=4
    go gl-slow-frame 600 probe BACKEND=gl FRAME_MS=9000 REPEATS=1 OPS=control_free,write_texture,create_texture
    ;;
esac

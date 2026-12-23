import json, os, select, signal, socket, sys, threading, time
import gi
gi.require_version("Gio", "2.0")
from gi.repository import Gio, GLib
way, delay, out = sys.argv[1], float(sys.argv[2]), open(sys.argv[3], "a", buffering=1)
loop = GLib.MainLoop()


def say(what, **more):
    out.write(json.dumps({"t": round(time.monotonic(), 3), "what": what, **more}) + "\n")


signal.signal(signal.SIGTERM, lambda *_: (say("SIGTERM"), os._exit(0)))
signal.signal(signal.SIGHUP, lambda *_: say("SIGHUP"))
display = socket.socket(socket.AF_UNIX)
display.connect(os.path.join(os.environ["XDG_RUNTIME_DIR"], os.environ["WAYLAND_DISPLAY"]))


def watch_display():
    poll = select.poll()
    poll.register(display, select.POLLIN | select.POLLHUP)
    poll.poll()
    say("display gone")


threading.Thread(target=watch_display, daemon=True).start()
bus = Gio.bus_get_sync(Gio.BusType.SESSION)
bus.set_exit_on_close(False)
bus.connect("closed", lambda *_: say("bus gone"))


def call(name, path, interface, method, args, reply=None):
    return bus.call_sync(name, path, interface, method, args, GLib.VariantType(reply) if reply else None, Gio.DBusCallFlags.NONE, 20000, None)


def later(answer):
    def run():
        try:
            answer()
            say("answered")
        except GLib.Error as problem:
            say("answer refused", problem=problem.message[:160])
        return False
    GLib.timeout_add(int(delay * 1000), run)


if way == "portal":
    PORTAL = ("org.freedesktop.portal.Desktop", "/org/freedesktop/portal/desktop")
    sender = bus.get_unique_name()[1:].replace(".", "_")
    session = f"/org/freedesktop/portal/desktop/session/{sender}/ardiaprobe"
    request = f"/org/freedesktop/portal/desktop/request/{sender}/ardiarequest"

    def changed(_bus, _sender, _path, _interface, _signal, args):
        handle, state = args.unpack()
        say("portal state", state=state)
        if state.get("session-state") == 2:
            later(lambda: call(*PORTAL, "org.freedesktop.portal.Inhibit", "QueryEndResponse", GLib.Variant("(o)", (session,))))

    bus.signal_subscribe(PORTAL[0], "org.freedesktop.portal.Inhibit", "StateChanged", PORTAL[1], None, 0, changed)
    bus.signal_subscribe(PORTAL[0], "org.freedesktop.portal.Request", "Response", request, None, 0, lambda *a: say("portal created", response=a[5].unpack()[0]))
    began = time.monotonic()
    try:
        version = call(*PORTAL, "org.freedesktop.DBus.Properties", "Get", GLib.Variant("(ss)", ("org.freedesktop.portal.Inhibit", "version"))).unpack()[0]
        call(*PORTAL, "org.freedesktop.portal.Inhibit", "CreateMonitor", GLib.Variant("(sa{sv})", ("", {"handle_token": GLib.Variant("s", "ardiarequest"), "session_handle_token": GLib.Variant("s", "ardiaprobe")})))
        say("ready", version=version, took=round(time.monotonic() - began, 2))
    except GLib.Error as problem:
        say("not offered", problem=problem.message[:200])
elif way == "gnome":
    MANAGER = ("org.gnome.SessionManager", "/org/gnome/SessionManager", "org.gnome.SessionManager")
    try:
        client = call(*MANAGER, "RegisterClient", GLib.Variant("(ss)", ("dev.ardia.Probe", ""))).unpack()[0]

        def told(_bus, _sender, _path, _interface, name, args):
            say(f"client {name}", args=args.unpack())
            respond = lambda: call(MANAGER[0], client, "org.gnome.SessionManager.ClientPrivate", "EndSessionResponse", GLib.Variant("(bs)", (True, "")))
            if name == "QueryEndSession":
                respond()
            elif name == "EndSession":
                later(respond)
            elif name == "Stop":
                os._exit(0)

        bus.signal_subscribe(MANAGER[0], "org.gnome.SessionManager.ClientPrivate", None, client, None, 0, told)
        say("ready", client=client)
    except GLib.Error as problem:
        say("not offered", problem=problem.message[:200])
else:
    say("ready")
loop.run()

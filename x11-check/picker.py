import sys
import dbus, dbus.lowlevel, dbus.mainloop.glib, dbus.service
from gi.repository import GLib

dbus.mainloop.glib.DBusGMainLoop(set_as_default=True)
bus = dbus.SessionBus()
NAME = "org.freedesktop.portal.Desktop"
CHOOSER = "org.freedesktop.portal.FileChooser"
target = "file://" + sys.argv[1]


class Portal(dbus.service.Object):
    @dbus.service.method(CHOOSER, in_signature="ssa{sv}", out_signature="o", sender_keyword="sender")
    def SaveFile(self, parent, title, options, sender=None):
        path = f"/org/freedesktop/portal/desktop/request/{sender[1:].replace('.', '_')}/{options['handle_token']}"

        def answer():
            said = dbus.lowlevel.SignalMessage(path, "org.freedesktop.portal.Request", "Response")
            said.append(dbus.UInt32(0), dbus.Dictionary({"uris": dbus.Array([target], signature="s")}, signature="sv"), signature="ua{sv}")
            bus.send_message(said)
            print("answered a save request", flush=True)
            return False

        GLib.timeout_add(200, answer)
        return dbus.ObjectPath(path)

    @dbus.service.method(dbus.PROPERTIES_IFACE, in_signature="ss", out_signature="v")
    def Get(self, interface, name):
        if interface == CHOOSER and name == "version":
            return dbus.UInt32(4)
        raise dbus.exceptions.DBusException("not here", name="org.freedesktop.DBus.Error.UnknownProperty")

    @dbus.service.method(dbus.PROPERTIES_IFACE, in_signature="s", out_signature="a{sv}")
    def GetAll(self, interface):
        return dbus.Dictionary({"version": dbus.UInt32(4)} if interface == CHOOSER else {}, signature="sv")


got = bus.request_name(NAME, dbus.bus.NAME_FLAG_DO_NOT_QUEUE)
if got != dbus.bus.REQUEST_NAME_REPLY_PRIMARY_OWNER:
    print("another file picker service is running", flush=True)
    sys.exit(3)
portal = Portal(bus, "/org/freedesktop/portal/desktop")
print("ready", flush=True)
GLib.MainLoop().run()

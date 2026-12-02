import gi

gi.require_version("Gtk", "3.0")
from gi.repository import Gtk

window = Gtk.Window(title="Accessibility Fixture")
window.set_default_size(480, 420)
window.connect("destroy", Gtk.main_quit)

box = Gtk.Box(orientation=Gtk.Orientation.VERTICAL, spacing=8)
window.add(box)

status = Gtk.Label(label="Ready")
box.pack_start(status, False, False, 0)

entry = Gtk.Entry()
entry.set_text("Initial")
entry.get_accessible().set_name("Message")
entry.get_accessible().set_description("Editable message")
box.pack_start(entry, False, False, 0)

button = Gtk.Button(label="Apply")
button.connect("clicked", lambda _: status.set_text("Applied"))
box.pack_start(button, False, False, 0)

check = Gtk.CheckButton(label="Enabled")
box.pack_start(check, False, False, 0)

expander = Gtk.Expander(label="Details")
expander.add(Gtk.Label(label="More"))
box.pack_start(expander, False, False, 0)

items = Gtk.ListBox()
items.get_accessible().set_name("Items")
for title in ["First item", "Second item"]:
    row = Gtk.ListBoxRow()
    row.get_accessible().set_name(title)
    row.add(Gtk.Label(label=title))
    items.add(row)
box.pack_start(items, True, True, 0)

window.show_all()
window.present()
Gtk.main()

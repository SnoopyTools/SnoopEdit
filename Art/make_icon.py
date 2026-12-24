# Draws the SnoopEdit app icon (1024x1024), a sibling of SnoopVideo's.
import cairocffi as cairo, math
S = 1024
s = cairo.ImageSurface(cairo.FORMAT_RGB24, S, S); c = cairo.Context(s)
g = cairo.LinearGradient(0, 0, 0, S); g.add_color_stop_rgb(0, .12, .08, .27); g.add_color_stop_rgb(1, .27, .11, .51)
c.set_source(g); c.paint()
def rr(x, y, w, h, r):
    c.new_sub_path()
    for cx, cy, a in ((x+w-r, y+r, -90), (x+w-r, y+h-r, 0), (x+r, y+h-r, 90), (x+r, y+r, 180)):
        c.arc(cx, cy, r, math.radians(a), math.radians(a+90))
    c.close_path()
# three timeline tracks, split at the playhead
c.set_source_rgb(.07, .07, .095); c.rectangle(0, 236, S, 552); c.fill()
rows = [(280, 110, [(90, 330, (.28, .28, .37)), (560, 330, (.18, .77, 1))]),
        (414, 210, [(-40, 520, (1, .77, 0)), (548, 540, (1, .77, 0))]),
        (648, 96, [(170, 310, (.28, .28, .37)), (548, 250, (.18, .77, 1))])]
for y, h, clips in rows:
    for x, w, col in clips:
        rr(x, y, w, h, 24); c.set_source_rgb(*col); c.fill()
c.set_source_rgb(.16, .12, .24)
for i in range(16):
    for x0, x1 in ((0, 450), (580, 1024)):
        x = x0 + 28 + i * 30
        if x < x1 - 10:
            h = 40 + 90 * abs(math.sin(i * 1.7 + x0)); rr(x, 519 - h/2, 13, h, 6.5); c.fill()
# playhead
c.set_source_rgb(1, .27, .23); c.rectangle(505, 200, 18, 660); c.fill()
c.move_to(452, 150); c.line_to(576, 150); c.line_to(514, 246); c.close_path(); c.fill()
s.write_to_png("Art/icon-1024.png")
from PIL import Image
i = Image.open("Art/icon-1024.png").convert("RGB"); i.save("Art/icon-1024.png"); i.save("Resources/Assets.xcassets/AppIcon.appiconset/AppIcon.png")

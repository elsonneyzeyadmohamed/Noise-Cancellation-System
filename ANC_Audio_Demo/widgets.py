"""Small custom Tk widgets (canvas based) used by the dashboard."""
import tkinter as tk

import theme
from theme import (BG, CARD, CARD2, BORDER, TEXT, MUTED, FAINT, PRIMARY, PRIMARY_H, PRIMARY_D, REC, ENH, WARN,
                   blend)


def rounded(c, x1, y1, x2, y2, r, **kw):
    r = max(0, min(r, (x2 - x1) / 2, (y2 - y1) / 2))
    pts = [x1 + r, y1, x2 - r, y1, x2, y1, x2, y1 + r, x2, y2 - r, x2, y2, x2 - r, y2,
           x1 + r, y2, x1, y2, x1, y2 - r, x1, y1 + r, x1, y1]
    return c.create_polygon(pts, smooth=True, **kw)


def draw_icon(c, name, cx, cy, s, color):
    h = s / 2
    if name == "play":
        c.create_polygon(cx - h * .7, cy - h, cx - h * .7, cy + h, cx + h, cy, fill=color, outline=color)
    elif name == "pause":
        w = s * .27
        c.create_rectangle(cx - h * .8, cy - h, cx - h * .8 + w, cy + h, fill=color, outline=color)
        c.create_rectangle(cx + h * .8 - w, cy - h, cx + h * .8, cy + h, fill=color, outline=color)
    elif name == "stop":
        c.create_rectangle(cx - h * .85, cy - h * .85, cx + h * .85, cy + h * .85, fill=color, outline=color)
    elif name == "rec":
        c.create_oval(cx - h * .9, cy - h * .9, cx + h * .9, cy + h * .9, fill=color, outline=color)
    elif name == "save":
        c.create_line(cx, cy - h, cx, cy + h * .35, fill=color, width=2)
        c.create_line(cx - h * .6, cy - h * .25, cx, cy + h * .4, cx + h * .6, cy - h * .25, fill=color, width=2)
        c.create_line(cx - h, cy + h, cx + h, cy + h, fill=color, width=2)
    elif name == "refresh":
        c.create_arc(cx - h * .85, cy - h * .85, cx + h * .85, cy + h * .85, start=40, extent=270,
                     style="arc", outline=color, width=2)
        c.create_polygon(cx + h * .85, cy - h * .95, cx + h * .95, cy - h * .15, cx + h * .15, cy - h * .45,
                         fill=color, outline=color)
    elif name == "plug":
        c.create_oval(cx - h, cy - h * .45, cx - h * .1, cy + h * .45, outline=color, width=2)
        c.create_oval(cx + h * .1, cy - h * .45, cx + h, cy + h * .45, outline=color, width=2)
        c.create_line(cx - h * .1, cy, cx + h * .1, cy, fill=color, width=2)
    elif name == "trash":
        c.create_rectangle(cx - h * .7, cy - h * .5, cx + h * .7, cy + h, outline=color, width=2)
        c.create_line(cx - h, cy - h * .5, cx + h, cy - h * .5, fill=color, width=2)
        c.create_line(cx - h * .3, cy - h * .8, cx + h * .3, cy - h * .8, fill=color, width=2)


class Card(tk.Frame):
    """Flat panel with a hairline border and an optional small-caps title."""

    def __init__(self, parent, title=None, pad=14, bg=CARD, right=None):
        super().__init__(parent, bg=bg, highlightthickness=1, highlightbackground=BORDER, highlightcolor=BORDER)
        if title:
            head = tk.Frame(self, bg=bg)
            head.pack(fill="x", padx=pad, pady=(pad - 2, 8))
            tk.Label(head, text=title.upper(), font=theme.F.tiny_b, fg=MUTED, bg=bg).pack(side="left")
            self.head = head
        self.body = tk.Frame(self, bg=bg)
        self.body.pack(fill="both", expand=True, padx=pad, pady=(0 if title else pad, pad))


class Btn(tk.Canvas):
    """Flat rounded button with hover / pressed / disabled states and optional drawn icon."""
    STYLES = {  # fill, hover, pressed, text
        "primary": (PRIMARY, PRIMARY_H, PRIMARY_D, "#ffffff"),
        "secondary": (CARD2, "#26374c", "#2d435d", TEXT),
        "danger": (REC, "#ff7a85", "#d94452", "#ffffff"),
        "success": ("#1fb98a", "#2fe0a8", "#17956f", "#06231a"),
        "ghost": (CARD, CARD2, "#26374c", MUTED),
    }

    def __init__(self, parent, text="", command=None, style="secondary", icon=None, width=None, height=34,
                 radius=8, font=None):
        super().__init__(parent, height=height, bg=parent.cget("bg"), highlightthickness=0, bd=0, cursor="hand2")
        self.text, self.command, self.style, self.icon = text, command, style, icon
        self.radius, self.font = radius, font or theme.F.body_b
        self.enabled, self._hover, self._down = True, False, False
        pad = 18
        w = width or (self.font.measure(text) + pad * 2 + (22 if icon else 0))
        self.configure(width=w)
        self.bind("<Configure>", lambda e: self._draw())
        self.bind("<Enter>", lambda e: self._set(hover=True))
        self.bind("<Leave>", lambda e: self._set(hover=False, down=False))
        self.bind("<ButtonPress-1>", lambda e: self._set(down=True))
        self.bind("<ButtonRelease-1>", self._release)
        self._draw()

    def _set(self, hover=None, down=None):
        if hover is not None:
            self._hover = hover
        if down is not None:
            self._down = down
        self._draw()

    def _release(self, e):
        was = self._down
        self._set(down=False)
        if was and self.enabled and 0 <= e.x <= self.winfo_width() and 0 <= e.y <= self.winfo_height() and self.command:
            self.command()

    def configure_btn(self, text=None, style=None, icon="__keep__", enabled=None, command=None):
        if text is not None:
            self.text = text
        if style is not None:
            self.style = style
        if icon != "__keep__":
            self.icon = icon
        if command is not None:
            self.command = command
        if enabled is not None:
            self.enabled = enabled
            self.config(cursor="hand2" if enabled else "arrow")
        self._draw()

    def _draw(self):
        self.delete("all")
        w, h = self.winfo_width(), self.winfo_height()
        if w < 4:
            w, h = int(self.cget("width")), int(self.cget("height"))
        fill, hov, prs, fg = self.STYLES[self.style]
        if not self.enabled:
            fill, fg = blend(self.master.cget("bg"), fill, .28), blend(self.master.cget("bg"), fg, .45)
        elif self._down:
            fill = prs
        elif self._hover:
            fill = hov
        if self.style == "secondary" and self.enabled:
            rounded(self, 1, 1, w - 1, h - 1, self.radius, fill=BORDER, outline="")
            rounded(self, 2, 2, w - 2, h - 2, self.radius - 1, fill=fill, outline="")
        else:
            rounded(self, 1, 1, w - 1, h - 1, self.radius, fill=fill, outline="")
        tw = self.font.measure(self.text) if self.text else 0
        iw = 14 if self.icon else 0
        gap = 8 if (self.icon and self.text) else 0
        x0 = (w - (iw + gap + tw)) / 2
        if self.icon:
            draw_icon(self, self.icon, x0 + iw / 2, h / 2, 11, fg)
        if self.text:
            self.create_text(x0 + iw + gap + tw / 2, h / 2, text=self.text, font=self.font, fill=fg)


class Segmented(tk.Canvas):
    """Pill-shaped segmented selector bound to a StringVar."""

    def __init__(self, parent, options, variable, command=None, height=30, width=None, font=None):
        super().__init__(parent, height=height, bg=parent.cget("bg"), highlightthickness=0, bd=0)
        self.options, self.var, self.command = list(options), variable, command
        self.font = font or theme.F.small_b
        self.enabled = True
        total = width or sum(self.font.measure(o) + 28 for o in self.options)
        self.configure(width=total)
        self.bind("<Configure>", lambda e: self._draw())
        self.bind("<ButtonPress-1>", self._click)
        self.var.trace_add("write", lambda *a: self._draw())
        self._draw()

    def set_enabled(self, on):
        self.enabled = on
        self.config(cursor="hand2" if on else "arrow")
        self._draw()

    def _click(self, e):
        if not self.enabled:
            return
        i = min(int(e.x / (self.winfo_width() / len(self.options))), len(self.options) - 1)
        if self.options[i] != self.var.get():
            self.var.set(self.options[i])
            if self.command:
                self.command(self.options[i])

    def _draw(self):
        self.delete("all")
        w, h = self.winfo_width(), self.winfo_height()
        if w < 4:
            w, h = int(self.cget("width")), int(self.cget("height"))
        rounded(self, 0, 0, w, h, h / 2, fill=theme.INPUT, outline="")
        seg = w / len(self.options)
        for i, o in enumerate(self.options):
            on = o == self.var.get()
            if on:
                rounded(self, i * seg + 3, 3, (i + 1) * seg - 3, h - 3, (h - 6) / 2,
                        fill=PRIMARY if self.enabled else blend(theme.INPUT, PRIMARY, .35), outline="")
            col = "#ffffff" if on else (MUTED if self.enabled else FAINT)
            self.create_text((i + .5) * seg, h / 2, text=o, font=self.font, fill=col)


class StatusPill(tk.Canvas):
    """Rounded state badge with a dot that can pulse (live) or blink (recording)."""

    def __init__(self, parent, height=30):
        super().__init__(parent, height=height, bg=parent.cget("bg"), highlightthickness=0, bd=0)
        self._text, self._color, self._anim, self._phase, self._job = "OFFLINE", FAINT, None, 0.0, None
        self._draw()

    def set(self, text, color, anim=None):
        self._text, self._color, self._anim = text, color, anim
        if self._job is None and anim:
            self._tick()
        self._draw()

    def _tick(self):
        self._phase = (self._phase + 0.12) % 6.2832
        self._draw()
        self._job = self.after(50, self._tick) if self._anim else None

    def _draw(self):
        import math
        self.delete("all")
        f = theme.F.small_b
        w = f.measure(self._text) + 46
        h = int(self.cget("height"))
        self.configure(width=w)
        rounded(self, 0, 0, w, h, h / 2, fill=blend(self.master.cget("bg"), self._color, .16), outline="")
        a = 1.0
        if self._anim == "pulse":
            a = .55 + .45 * (math.sin(self._phase) * .5 + .5)
        elif self._anim == "blink":
            a = 1.0 if math.sin(self._phase) > 0 else .25
        dot = blend(self.master.cget("bg"), self._color, a)
        if self._anim == "pulse":
            r = 4 + 3 * (math.sin(self._phase) * .5 + .5)
            self.create_oval(17 - r, h / 2 - r, 17 + r, h / 2 + r, fill=blend(self.master.cget("bg"), self._color, .25), outline="")
        self.create_oval(13, h / 2 - 4, 21, h / 2 + 4, fill=dot, outline="")
        self.create_text(30, h / 2, text=self._text, anchor="w", font=f, fill=self._color)


class KpiCard(tk.Frame):
    """Headline number with a small caption underneath."""

    def __init__(self, parent, title, color=TEXT):
        super().__init__(parent, bg=CARD, highlightthickness=1, highlightbackground=BORDER)
        self.color = color
        bar = tk.Frame(self, bg=color, height=2)
        bar.pack(fill="x")
        tk.Label(self, text=title.upper(), font=theme.F.tiny_b, fg=MUTED, bg=CARD, anchor="w").pack(fill="x", padx=14, pady=(10, 0))
        self.value = tk.Label(self, text="—", font=theme.F.kpi, fg=color, bg=CARD, anchor="w")
        self.value.pack(fill="x", padx=14)
        self.cap = tk.Label(self, text=" ", font=theme.F.small, fg=MUTED, bg=CARD, anchor="w", justify="left")
        self.cap.pack(fill="x", padx=14, pady=(0, 12))

    def set(self, value, caption=" ", color=None):
        self.value.config(text=value, fg=color or self.color)
        self.cap.config(text=caption)


class _Bar(tk.Canvas):
    def __init__(self, parent, height):
        super().__init__(parent, height=height, bg=parent.cget("bg"), highlightthickness=0, bd=0)
        self.frac, self.enabled, self.color = 0.0, True, ENH
        self.bind("<Configure>", lambda e: self._draw())

    def set_enabled(self, on):
        self.enabled = on
        self._draw()


class ProgressBar(_Bar):
    def __init__(self, parent, height=8):
        super().__init__(parent, height)

    def set(self, frac, color=None):
        self.frac = max(0.0, min(1.0, frac))
        if color:
            self.color = color
        self._draw()

    def _draw(self):
        self.delete("all")
        w, h = self.winfo_width(), self.winfo_height()
        rounded(self, 0, 0, w, h, h / 2, fill=theme.INPUT, outline="")
        if self.frac > 0:
            rounded(self, 0, 0, max(h, w * self.frac), h, h / 2, fill=self.color, outline="")


class SeekBar(_Bar):
    """Draggable slider. ``on_change(frac, final)`` fires while dragging and on release."""

    def __init__(self, parent, on_change=None, height=22, color=PRIMARY, thumb=True):
        super().__init__(parent, height)
        self.on_change, self.color, self.thumb, self.dragging = on_change, color, thumb, False
        self.bind("<ButtonPress-1>", self._press)
        self.bind("<B1-Motion>", self._drag)
        self.bind("<ButtonRelease-1>", self._release)

    def set(self, frac):
        if not self.dragging:
            self.frac = max(0.0, min(1.0, frac))
            self._draw()

    def _frac_at(self, x):
        w = max(self.winfo_width() - 16, 1)
        return max(0.0, min(1.0, (x - 8) / w))

    def _press(self, e):
        if self.enabled:
            self.dragging = True
            self.frac = self._frac_at(e.x)
            self._draw()
            self.on_change and self.on_change(self.frac, False)

    def _drag(self, e):
        if self.enabled and self.dragging:
            self.frac = self._frac_at(e.x)
            self._draw()
            self.on_change and self.on_change(self.frac, False)

    def _release(self, e):
        if self.enabled and self.dragging:
            self.dragging = False
            self.frac = self._frac_at(e.x)
            self._draw()
            self.on_change and self.on_change(self.frac, True)

    def _draw(self):
        self.delete("all")
        w, h = self.winfo_width(), self.winfo_height()
        y, th = h / 2, 6
        col = self.color if self.enabled else FAINT
        rounded(self, 8, y - th / 2, w - 8, y + th / 2, th / 2, fill=theme.INPUT, outline="")
        x = 8 + (w - 16) * self.frac
        if self.frac > 0:
            rounded(self, 8, y - th / 2, max(x, 8 + th), y + th / 2, th / 2, fill=col, outline="")
        if self.thumb and self.enabled:
            r = 7 if not self.dragging else 8
            self.create_oval(x - r, y - r, x + r, y + r, fill="#ffffff", outline=blend(col, BG, .4), width=2)


def sep(parent, bg=BORDER, vertical=False, pad=0):
    f = tk.Frame(parent, bg=bg, width=1 if vertical else 0, height=0 if vertical else 1)
    return f

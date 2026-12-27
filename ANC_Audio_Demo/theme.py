"""Colour palette, fonts and ttk styling for the dashboard (dark engineering theme)."""
from tkinter import font as tkfont
from tkinter import ttk

# ---- surfaces
BG = "#0d131b"        # window
HEADER = "#101822"    # top bar
CARD = "#161f2b"      # cards / plot area
CARD2 = "#1c2837"     # raised elements inside cards
INPUT = "#0f1822"     # entries, combo boxes
BORDER = "#26364b"
# ---- text
TEXT = "#e7eef7"
MUTED = "#8fa4bb"
FAINT = "#5b7088"
# ---- accents
PRIMARY = "#3b8cff"
PRIMARY_H = "#5a9fff"
PRIMARY_D = "#2a6fd0"
ORIG = "#5aa9ff"      # original microphone (d_q)
ENH = "#2fe0a8"       # enhanced output (e1_out)
DIFF = "#b58cff"
WARN = "#ffb84d"
REC = "#ff5a67"
OK = "#2fe0a8"

F = None              # Fonts instance, created once the Tk root exists


def blend(c1, c2, t):
    """Mix two #rrggbb colours (t = 0 -> c1, t = 1 -> c2)."""
    a = [int(c1[i:i + 2], 16) for i in (1, 3, 5)]
    b = [int(c2[i:i + 2], 16) for i in (1, 3, 5)]
    return "#%02x%02x%02x" % tuple(round(x + (y - x) * t) for x, y in zip(a, b))


class Fonts:
    def __init__(self, root):
        have = set(tkfont.families(root))
        pick = lambda names, default: next((n for n in names if n in have), default)
        self.family = pick(["Segoe UI", "SF Pro Text", "Inter", "Helvetica Neue", "Roboto", "Ubuntu",
                            "DejaVu Sans", "Arial"], "TkDefaultFont")
        self.mono = pick(["Cascadia Mono", "Consolas", "SF Mono", "Menlo", "DejaVu Sans Mono",
                          "Courier New"], "TkFixedFont")
        mk = lambda size, weight="normal", fam=None: tkfont.Font(root=root, family=fam or self.family,
                                                                size=size, weight=weight)
        self.body, self.body_b = mk(10), mk(10, "bold")
        self.small, self.small_b = mk(9), mk(9, "bold")
        self.tiny_b = mk(8, "bold")
        self.h1, self.h2 = mk(16, "bold"), mk(11, "bold")
        self.kpi, self.kpi_s = mk(21, "bold"), mk(13, "bold")
        self.mono_s, self.mono_b = mk(9, fam=self.mono), mk(11, "bold", self.mono)


def init(root):
    global F
    F = Fonts(root)
    root.option_add("*TCombobox*Listbox.background", INPUT)
    root.option_add("*TCombobox*Listbox.foreground", TEXT)
    root.option_add("*TCombobox*Listbox.selectBackground", PRIMARY)
    root.option_add("*TCombobox*Listbox.selectForeground", "#ffffff")
    root.option_add("*TCombobox*Listbox.font", F.body)
    st = ttk.Style(root)
    st.theme_use("clam")
    for name, widget in (("Dark.TCombobox", "TCombobox"), ("Dark.TSpinbox", "TSpinbox"), ("Dark.TEntry", "TEntry")):
        st.configure(name, fieldbackground=INPUT, background=CARD2, foreground=TEXT, bordercolor=BORDER,
                     lightcolor=INPUT, darkcolor=INPUT, arrowcolor=MUTED, insertcolor=TEXT,
                     selectbackground=PRIMARY, selectforeground="#ffffff", padding=5, relief="flat")
        st.map(name,
               fieldbackground=[("readonly", INPUT), ("disabled", BG)],
               foreground=[("disabled", FAINT)],
               bordercolor=[("focus", PRIMARY), ("hover", FAINT)],
               arrowcolor=[("disabled", FAINT), ("hover", TEXT)],
               selectbackground=[("readonly", INPUT)], selectforeground=[("readonly", TEXT)])
    return F

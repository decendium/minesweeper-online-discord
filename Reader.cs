// Reads the Minesweeper Online page through Windows accessibility (MSAA and
// IAccessible2), the interfaces screen readers use. It is read-only: it never
// clicks, types, injects code or touches the app's files.
using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.RegularExpressions;
using Accessibility;

public class GameView
{
    public string Url = "";
    public bool HasBoard;
    public int Width, Height;
    public string Level = "";        // name of the highlighted difficulty, if shown
    public bool NoGuessing;
    public string Face = "";         // "unpressed", "win", "lose", ...
    public int Seconds = -1;         // game clock, -1 if hidden
    public long ClockReadAt;         // when Seconds was read, in Unix milliseconds
    public int Counter = -1;         // mines left according to the page, -1 if unreadable
    public int TotalMines;           // 0 if unknown
    public int Flags;
    public int Opened;               // safe cells opened
    public int Solved3BV;            // 3BV cleared so far
    public string Result = "";       // text of the results panel, if shown
}

public static class PageReader
{
    [ComImport, Guid("6d5140c1-7436-11ce-8034-00aa006009fa"),
     InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IServiceProvider
    {
        [PreserveSig]
        int QueryService(ref Guid service, ref Guid iid, out IntPtr obj);
    }

    [UnmanagedFunctionPointer(CallingConvention.StdCall)]
    delegate int GetAttributesFn(IntPtr self, [MarshalAs(UnmanagedType.BStr)] out string text);

    [DllImport("oleacc.dll")]
    static extern int AccessibleObjectFromWindow(IntPtr hwnd, uint id, ref Guid iid,
        [MarshalAs(UnmanagedType.Interface)] out object o);
    [DllImport("oleacc.dll")]
    static extern int AccessibleChildren(IAccessible parent, int start, int count,
        [Out] object[] children, out int got);
    [DllImport("user32.dll")]
    static extern IntPtr SendMessageTimeout(IntPtr h, int msg, IntPtr w, IntPtr l,
        uint flags, uint timeoutMs, out IntPtr result);
    delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll")]
    static extern bool EnumWindows(EnumProc cb, IntPtr l);
    [DllImport("user32.dll")]
    static extern bool EnumChildWindows(IntPtr h, EnumProc cb, IntPtr l);
    [DllImport("user32.dll")]
    static extern uint GetWindowThreadProcessId(IntPtr h, out int processId);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    static extern int GetClassName(IntPtr h, StringBuilder s, int n);

    static Guid IID_IAccessible = new Guid("618736e0-3c3d-11cf-810c-00aa00389b71");
    static Guid IID_IAccessible2 = new Guid("E89F726E-C4F4-4c19-BB19-B647D7FA8478");
    // IUnknown (3) + IDispatch (4) + IAccessible (21) + 17 IAccessible2 methods before it.
    const int GetAttributesSlot = 45;

    class Cell
    {
        public IntPtr Element;
        public int X, Y;
        public int Type = Closed;    // Closed, Flagged, 0-8, or 10+ for a revealed mine
    }
    const int Closed = -1, Flagged = -2;

    static readonly Regex CellId = new Regex(@"^cell_(\d+)_(\d+)$", RegexOptions.Compiled);
    static readonly Regex Digit = new Regex(@"_top-area-num(\S+)", RegexOptions.Compiled);
    static readonly Regex FaceName = new Regex(@"_top-area-face-(\S+)", RegexOptions.Compiled);
    static readonly Regex TypeName = new Regex(@"_type(\d+)", RegexOptions.Compiled);
    // Pages that can hold a board. Others (rankings, chat...) are not searched.
    // Other languages put a code first, e.g. online/de/game/1.
    static readonly Regex BoardPage = new Regex(@"online/(?:[a-z]{2}/)?(game|start|new-game|pvp|arena|championship)", RegexOptions.Compiled);

    // The level buttons' numbers, so names are the same in every site language.
    static readonly Dictionary<string, string> Levels = new Dictionary<string, string> {
        { "1", "Beginner" }, { "2", "Intermediate" }, { "3", "Expert" }, { "4", "Custom" },
        { "11", "Easy" }, { "12", "Medium" }, { "13", "Hard" }, { "14", "Evil" }, { "15", "Custom" } };

    // Elements found on the current page, reused until the page replaces them.
    static IntPtr window;
    static string url = "";
    static readonly Dictionary<string, IntPtr> elements = new Dictionary<string, IntPtr>();
    static readonly List<Cell> cells = new List<Cell>();
    static string level = "", result = "";
    static bool noGuessing;
    static int totalMines, nextCell;
    static DateTime searchedAt, changedAt;
    static int extraSearches, searched;

    // Why the last Read came back empty or incomplete, for the log. "" when all is well.
    public static string Status = "";

    public static bool HasPage(int processId) { return FindWidget(processId) != IntPtr.Zero; }

    // Returns null when the page can't be read right now (loading, or not a game window).
    public static GameView Read(int processId)
    {
        Status = "";
        IntPtr widget = FindWidget(processId);
        if (widget == IntPtr.Zero) { Status = "the page window is gone"; return null; }

        object o;
        int hr = AccessibleObjectFromWindow(widget, 0xFFFFFFFC, ref IID_IAccessible, out o);
        if (hr != 0) { Status = "the page window can't be opened, error 0x" + hr.ToString("X8"); return null; }
        var root = (IAccessible)o;
        string address = null;
        try { address = root.get_accValue(0); } catch { }
        if (string.IsNullOrEmpty(address))
        {
            object role = null;
            try { role = root.get_accRole(0); } catch { }
            Status = role is int && (int)role == 15 /* document */
                ? "the game answered, but its page is empty"
                : "the game's accessibility is off, role " + (role ?? "unknown");
            Wake(processId, widget, root);
            return null;
        }

        var view = new GameView { Url = address };
        if (!BoardPage.IsMatch(address)) { Forget(); url = address; return view; }

        bool changed = widget != window || address != url;
        if (changed)
        {
            window = widget; url = address;
            totalMines = 0; extraSearches = 0; changedAt = DateTime.UtcNow;
        }
        // No board yet? Keep looking, but only now and then once the page has had time to load.
        double wait = (DateTime.UtcNow - changedAt).TotalSeconds < 8 ? 1.5 : 15;
        if (changed || (cells.Count == 0 && (DateTime.UtcNow - searchedAt).TotalSeconds > wait)) Search(root);
        if (cells.Count == 0) { Status = "no board among the page's " + searched + " elements"; return view; }

        // If the page swapped its elements out, find the new ones and try once more.
        if (!Refresh(view)) { Search(root); if (cells.Count == 0 || !Refresh(view)) { Status = "the board changed while it was being read"; Forget(); return null; } }

        // Look again when the results panel doesn't fit the board: the game has just ended
        // and it isn't up yet, or a new game has started and the old one is still there.
        bool ended = view.Face == "win" || view.Face == "lose";
        if (ended == (result.Length == 0) && extraSearches < 4)
        {
            extraSearches++;
            Search(root);
            if (cells.Count == 0 || !Refresh(view)) { Status = "the board changed while it was being read"; Forget(); return null; }
        }
        if (view.Seconds < 0) Status = "the clock can't be read";
        if (view.Counter < 0) Status += (Status == "" ? "" : ", ") + "the mine counter can't be read";
        view.Level = level;
        view.NoGuessing = noGuessing;
        view.Result = result;
        return view;
    }

    // Chromium builds its accessibility tree only for clients that behave like a screen
    // reader: ask for object 1, then for a name. Until it does, the page's window has no
    // object of its own and Windows answers in its place, so Chromium never hears the
    // question. The app's main window always answers for itself, so ask that one too.
    // Ask for nothing else yet: IAccessible2 calls at this point can leave the page empty
    // until the game is restarted.
    static void Wake(int processId, IntPtr widget, IAccessible page)
    {
        IntPtr ignored;
        SendMessageTimeout(widget, 0x003D /* WM_GETOBJECT */, IntPtr.Zero, (IntPtr)1, 2, 500, out ignored);
        Name(page);

        var windows = new List<IntPtr>();
        EnumWindows((h, l) =>
        {
            int owner;
            GetWindowThreadProcessId(h, out owner);
            var name = new StringBuilder(64);
            GetClassName(h, name, 64);
            if (owner == processId && name.ToString().StartsWith("Chrome_WidgetWin_")) windows.Add(h);
            return true;
        }, IntPtr.Zero);
        foreach (var h in windows)
        {
            object o;
            if (AccessibleObjectFromWindow(h, 0xFFFFFFFC, ref IID_IAccessible, out o) != 0) continue;
            Name((IAccessible)o);
            Marshal.ReleaseComObject(o);
        }
    }

    // The window holding the page. Chromium keeps it inside the main window, but moves it
    // under a hidden one while the game is minimized, so look through all of them.
    static IntPtr FindWidget(int processId)
    {
        IntPtr widget = IntPtr.Zero;
        EnumProc check = (h, l) =>
        {
            var name = new StringBuilder(64);
            GetClassName(h, name, 64);
            if (name.ToString() == "Chrome_RenderWidgetHostHWND") widget = h;
            return widget == IntPtr.Zero;
        };
        EnumWindows((h, l) =>
        {
            int owner;
            GetWindowThreadProcessId(h, out owner);
            if (owner == processId) EnumChildWindows(h, check, IntPtr.Zero);
            return widget == IntPtr.Zero;
        }, IntPtr.Zero);
        return widget;
    }

    // ----- finding the elements -----

    static void Forget()
    {
        foreach (var p in elements.Values) Marshal.Release(p);
        foreach (var c in cells) Marshal.Release(c.Element);
        elements.Clear();
        cells.Clear();
        level = result = "";
        noGuessing = false;
        nextCell = 0;
    }

    static void Search(IAccessible root)
    {
        Forget();
        searchedAt = DateTime.UtcNow;
        int budget = 15000;
        Walk(root, 0, ref budget);
        searched = 15000 - Math.Max(budget, 0);
    }

    static void Walk(IAccessible node, int depth, ref int budget)
    {
        if (--budget < 0 || depth > 40) return;
        IntPtr element = QueryIa2(node);
        string text = element == IntPtr.Zero ? null : Attributes(element) ?? "";
        bool keep = false, descend = true;
        if (text != null)
        {
            string id = Field(text, "id"), css = Field(text, "class");
            Match m;
            if (id.StartsWith("cell_") && (m = CellId.Match(id)).Success)
            {
                cells.Add(new Cell { Element = element, X = int.Parse(m.Groups[1].Value), Y = int.Parse(m.Groups[2].Value) });
                keep = true; descend = false;
            }
            else if (id.StartsWith("top_area_") && !elements.ContainsKey(id))
            {
                elements[id] = element;
                keep = true; descend = false;
            }
            else if (id == "GameResultBlock")
            {
                var sb = new StringBuilder();
                Leaves(node, sb, 0);
                result = Regex.Replace(sb.ToString(), @"\s+", " ").Trim();
                descend = false;
            }
            else if (id.StartsWith("level_select_") && css.EndsWith(" active") && level.Length == 0)
            {
                if (!Levels.TryGetValue(id.Substring("level_select_".Length), out level)) level = Name(node);
                descend = false;
            }
            else if (css.Contains("link_new_game_ng") && css.EndsWith(" active")) noGuessing = true;
            else if (css.Contains("menu-link") || css.StartsWith("fa ") || Field(text, "tag") == "footer") descend = false;
        }
        if (element != IntPtr.Zero && !keep) Marshal.Release(element);
        if (!descend) return;

        foreach (var child in Children(node))
        {
            Walk(child, depth + 1, ref budget);
            Marshal.ReleaseComObject(child);
        }
    }

    static void Leaves(IAccessible node, StringBuilder sb, int depth)
    {
        var kids = depth > 12 ? new List<IAccessible>() : Children(node);
        if (kids.Count == 0) sb.Append(Name(node));
        foreach (var k in kids) { Leaves(k, sb, depth + 1); Marshal.ReleaseComObject(k); }
    }

    static List<IAccessible> Children(IAccessible node)
    {
        var list = new List<IAccessible>();
        try
        {
            int count = node.accChildCount, got;
            if (count <= 0) return list;
            var raw = new object[count];
            AccessibleChildren(node, 0, count, raw, out got);
            for (int i = 0; i < got; i++) { var a = raw[i] as IAccessible; if (a != null) list.Add(a); }
        }
        catch { }
        return list;
    }

    static string Name(IAccessible node)
    {
        try { return node.get_accName(0) ?? ""; } catch { return ""; }
    }

    // ----- reading their current values -----

    static bool Refresh(GameView view)
    {
        IntPtr face;
        if (!elements.TryGetValue("top_area_face", out face)) return false;
        string text = Attributes(face);
        if (text == null) return false;
        view.Face = FaceName.Match(Field(text, "class")).Groups[1].Value;
        view.Seconds = Number("top_area_time_");
        view.ClockReadAt = (DateTime.UtcNow - new DateTime(1970, 1, 1)).Ticks / 10000;
        int before = Number("top_area_mines_");

        // Only unopened cells can change. Very large boards are spread over several reads.
        bool settled = result.Length == 0 && (DateTime.UtcNow - changedAt).TotalSeconds > 3;
        var clock = Stopwatch.StartNew();
        bool complete = true;
        for (int i = 0; i < cells.Count; i++)
        {
            var c = cells[nextCell];
            nextCell = (nextCell + 1) % cells.Count;
            // (Except in a replay, or while a new game is still replacing the old board.)
            if (c.Type >= 0 && settled) continue;
            text = Attributes(c.Element);
            if (text == null) return false;
            string css = Field(text, "class");
            if (css.Contains("_opened"))
            {
                var m = TypeName.Match(css);
                c.Type = m.Success ? int.Parse(m.Groups[1].Value) : 0;
            }
            else c.Type = css.Contains("_flag") ? Flagged : Closed;
            if (clock.ElapsedMilliseconds > 400) { complete = i == cells.Count - 1; break; }
        }

        view.HasBoard = true;
        Count(view);
        view.Counter = Number("top_area_mines_");
        // Flag and counter must come from the same moment. 999 is as high as the counter goes.
        if (complete && result.Length == 0 && before == view.Counter && before >= 0 && before < 999)
            totalMines = before + view.Flags;
        view.TotalMines = totalMines;
        return true;
    }

    // 3BV is the fewest left clicks that clear a board: one per opening, plus one per
    // numbered cell that touches no opening.
    static void Count(GameView view)
    {
        view.Flags = view.Opened = view.Solved3BV = 0;
        foreach (var c in cells) { view.Width = Math.Max(view.Width, c.X + 1); view.Height = Math.Max(view.Height, c.Y + 1); }
        int w = view.Width, h = view.Height;
        var type = new int[w, h];
        for (int x = 0; x < w; x++) for (int y = 0; y < h; y++) type[x, y] = Closed;
        foreach (var c in cells)
        {
            type[c.X, c.Y] = c.Type;
            if (c.Type == Flagged) view.Flags++;
            if (c.Type >= 0 && c.Type <= 8) view.Opened++;
        }

        var covered = new bool[w, h];
        var todo = new Stack<int[]>();
        for (int x = 0; x < w; x++) for (int y = 0; y < h; y++)
        {
            if (type[x, y] != 0 || covered[x, y]) continue;
            view.Solved3BV++;
            covered[x, y] = true;
            todo.Push(new[] { x, y });
            while (todo.Count > 0)
            {
                var p = todo.Pop();
                for (int i = Math.Max(0, p[0] - 1); i <= Math.Min(w - 1, p[0] + 1); i++)
                    for (int j = Math.Max(0, p[1] - 1); j <= Math.Min(h - 1, p[1] + 1); j++)
                    {
                        if (covered[i, j]) continue;
                        covered[i, j] = true;
                        if (type[i, j] == 0) todo.Push(new[] { i, j });
                    }
            }
        }
        for (int x = 0; x < w; x++) for (int y = 0; y < h; y++)
            if (type[x, y] >= 1 && type[x, y] <= 8 && !covered[x, y]) view.Solved3BV++;
    }

    static int Number(string prefix)
    {
        int value = 0;
        foreach (var place in new[] { "100", "10", "1" })
        {
            IntPtr e; int d;
            if (!elements.TryGetValue(prefix + place, out e)) return -1;
            var m = Digit.Match(Field(Attributes(e) ?? "", "class"));
            if (!m.Success || !int.TryParse(m.Groups[1].Value, out d) || d < 0 || d > 9) return -1;
            value = value * 10 + d;
        }
        return value;
    }

    // ----- IAccessible2 plumbing -----

    static readonly Dictionary<IntPtr, GetAttributesFn> functions = new Dictionary<IntPtr, GetAttributesFn>();

    static IntPtr QueryIa2(object node)
    {
        var provider = node as IServiceProvider;
        IntPtr p = IntPtr.Zero;
        if (provider == null) return p;
        try { if (provider.QueryService(ref IID_IAccessible, ref IID_IAccessible2, out p) != 0) return IntPtr.Zero; }
        catch { return IntPtr.Zero; }
        return p;
    }

    // Null means the element is gone; "" means it has no attributes.
    static string Attributes(IntPtr element)
    {
        IntPtr address = Marshal.ReadIntPtr(Marshal.ReadIntPtr(element), GetAttributesSlot * IntPtr.Size);
        GetAttributesFn fn;
        if (!functions.TryGetValue(address, out fn))
            functions[address] = fn = (GetAttributesFn)Marshal.GetDelegateForFunctionPointer(address, typeof(GetAttributesFn));
        string text;
        int hr = fn(element, out text);
        return hr < 0 ? null : text ?? "";
    }

    static string Field(string attributes, string name)
    {
        string key = name + ":";
        int at = attributes.StartsWith(key) ? 0 : attributes.IndexOf(";" + key, StringComparison.Ordinal) + 1;
        if (at == 0 && !attributes.StartsWith(key)) return "";
        at += key.Length;
        int end = attributes.IndexOf(';', at);
        return (end < 0 ? attributes.Substring(at) : attributes.Substring(at, end - at)).Trim();
    }
}

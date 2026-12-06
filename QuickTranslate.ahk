#Requires AutoHotkey v2.0
#SingleInstance Force
;==============================================================================
; QuickTranslate: select text in any app, press Ctrl+C twice, get a translation
; popup next to the mouse.
; Engine: Google Translate (public web endpoint, no API key needed)
; Default: anything -> Vietnamese; text that is already Vietnamese -> English
;==============================================================================

;------------------------------- Settings -------------------------------------
TARGET_LANG  := "vi"     ; translate into this language
REVERSE_LANG := "en"     ; used when the selection is already in TARGET_LANG ("" = off)
DOUBLE_MS    := 400      ; max gap between the two Ctrl+C presses (ms)
POPUP_W      := 520      ; popup text width (px at 100% display scaling)
FONT_NAME    := "Segoe UI"
FONT_SIZE    := 11
TIMEOUT_S    := 6        ; give up after this many seconds
MAX_CHARS    := 20000    ; longer selections are cut to this length
GT_URL       := "https://translate.googleapis.com/translate_a/single"
;------------------------------------------------------------------------------

CoordMode("Mouse", "Screen")
STARTUP_LNK := A_Startup "\QuickTranslate.lnk"
INI_FILE    := A_ScriptDir "\QuickTranslate.ini"

; One request object for the whole session = one HTTPS connection kept alive,
; so each translation skips the DNS + TCP + TLS setup.
gHttp := ComObject("WinHttp.WinHttpRequest.5.1")
gHttp.SetTimeouts(3000, 3000, 3000, TIMEOUT_S * 1000)
gWarmPending := false, gWarmStart := 0, gLastNet := 0
gBusy := false, gLastCopy := 0, gClipTick := 0
gPopup := "", gPopupText := ""
gCache := Map()

; First run: start with Windows by default (can be turned off from the tray menu).
if (IniRead(INI_FILE, "General", "AutoStart", "") = "")
    SetStartup(true)

A_IconTip := "QuickTranslate: select text, press Ctrl+C twice"
A_TrayMenu.Delete()
A_TrayMenu.Add("Start with Windows", ToggleStartup)
A_TrayMenu.Add()
A_TrayMenu.AddStandard()
if FileExist(STARTUP_LNK)
    A_TrayMenu.Check("Start with Windows")

OnClipboardChange(OnClip)
SetTimer(Warm, -100)                        ; open the connection right away
if !(A_Args.Length && A_Args[1] = "/silent")
    TrayTip("Select text anywhere, then press Ctrl+C twice.", "QuickTranslate is running", "Iconi Mute")

;------------------------------- Hotkeys --------------------------------------
; Ctrl+C copies as usual. A second Ctrl+C within DOUBLE_MS translates instead of
; copying again (so Office's "Ctrl+C twice" clipboard pane never opens).
$^c:: {
    global gLastCopy
    now := A_TickCount
    if (gLastCopy && now - gLastCopy <= DOUBLE_MS) {
        first := gLastCopy
        gLastCopy := 0
        SetTimer(() => TranslateClipboard(first), -1)
        return
    }
    gLastCopy := now
    Send("^c")
    Warm()                                  ; pre-open the connection while you press again
}

#HotIf IsObject(gPopup)
Esc::ClosePopup()
~LButton::
~RButton:: {
    MouseGetPos(, , &win)
    if (IsObject(gPopup) && win != gPopup.Hwnd)
        ClosePopup()
}
#HotIf

;------------------------------- Translation ----------------------------------
TranslateClipboard(firstTick) {
    global gBusy
    if gBusy
        return
    gBusy := true
    MouseGetPos(&mx, &my)
    try {
        ; The first Ctrl+C has normally already put the selection on the clipboard,
        ; so this loop usually exits at once.
        deadline := A_TickCount + 500
        while (gClipTick < firstTick && A_TickCount < deadline)
            Sleep(10)
        if (gClipTick < firstTick)          ; nothing was copied (no selection)
            return
        text := CleanText(A_Clipboard)
        if (text = "")
            return
        r := Translate(SubStr(text, 1, MAX_CHARS))
        ShowPopup(r.text, r.from " → " r.to, mx, my)
    } catch as e {
        ShowPopup("Could not translate: " e.Message, "error", mx, my)
    } finally {
        gBusy := false
        ToolTip()
    }
}

Translate(text) {
    if gCache.Has(text)                     ; repeated text: instant
        return gCache[text]
    sl := "auto", tl := TARGET_LANG, out := ""
    for i, chunk in SplitChunks(text, 4500) {
        r := GoogleTranslate(chunk, sl, tl)
        if (i = 1) {
            sl := r.src
            if (sl = TARGET_LANG && REVERSE_LANG != "") {   ; already Vietnamese -> reverse
                tl := REVERSE_LANG
                r := GoogleTranslate(chunk, sl, tl)
            }
        }
        out .= (out != "" && !RegExMatch(out, "\s$") ? " " : "") . r.text
    }
    if (gCache.Count > 300)
        gCache.Clear()
    return gCache[text] := {text: out, from: sl, to: tl}
}

GoogleTranslate(q, sl, tl) {
    json := HttpGet(GT_URL "?client=gtx&dt=t&dj=1&ie=UTF-8&oe=UTF-8&sl=" sl "&tl=" tl "&q=" UriEncode(q))
    out := "", pos := 1
    while (pos := RegExMatch(json, '"trans"\s*:\s*"((?:[^"\\]++|\\.)*+)"', &m, pos)) {
        out .= JsonUnescape(m[1])
        pos += m.Len
    }
    if (out = "")
        throw Error("unexpected reply from Google")
    return {text: out, src: RegExMatch(json, '"src"\s*:\s*"([^"]+)"', &s) ? s[1] : sl}
}

;------------------------------- Network --------------------------------------
HttpGet(url) {
    global gLastNet
    WaitWarm()
    gHttp.Open("GET", url, true)
    gHttp.SetRequestHeader("User-Agent", "Mozilla/5.0")
    gHttp.Send()
    SetTimer(WaitTip, -300)                 ; only appears if Google is slow
    try {
        ok := gHttp.WaitForResponse(TIMEOUT_S)
    } finally {
        SetTimer(WaitTip, 0)
    }
    if !ok {
        gHttp.Abort()
        throw Error("timed out, check the internet connection")
    }
    gLastNet := A_TickCount
    status := gHttp.Status
    if (status = 429)
        throw Error("Google is rate-limiting, wait a minute and retry")
    if (status != 200)
        throw Error("Google returned HTTP " status)
    try
        return Utf8Body(gHttp)
    return gHttp.ResponseText
}

WaitTip() => ToolTip("Translating…")

; Keep the HTTPS connection warm: the first Ctrl+C after a pause re-opens it in
; the background, so by the second Ctrl+C the handshake is already done.
Warm(*) {
    global gWarmPending, gWarmStart, gLastNet
    if gBusy
        return
    if gWarmPending {
        try {
            if !gHttp.WaitForResponse(0)
                return                      ; still in flight
        }
        gWarmPending := false
        gLastNet := gWarmStart
    }
    if (gLastNet && A_TickCount - gLastNet < 30000)
        return                              ; connection is still fresh
    try {
        gHttp.Open("GET", GT_URL "?client=gtx&dt=t&dj=1&sl=en&tl=" TARGET_LANG "&q=hi", true)
        gHttp.SetRequestHeader("User-Agent", "Mozilla/5.0")
        gHttp.Send()
        gWarmPending := true, gWarmStart := A_TickCount
    }
}

WaitWarm() {
    global gWarmPending, gLastNet
    if !gWarmPending
        return
    gWarmPending := false
    try {
        if gHttp.WaitForResponse(3)
            gLastNet := A_TickCount
    }
}

Utf8Body(req) {
    body := req.ResponseBody                ; SAFEARRAY of bytes
    size := body.MaxIndex() + 1
    if (size <= 0)
        return ""
    pData := NumGet(ComObjValue(body), 8 + A_PtrSize, "Ptr")   ; SAFEARRAY.pvData
    return StrGet(pData, size, "UTF-8")
}

UriEncode(str) {
    n := StrPut(str, "UTF-8")
    buf := Buffer(n)
    StrPut(str, buf, "UTF-8")
    out := ""
    Loop n - 1 {
        b := NumGet(buf, A_Index - 1, "UChar")
        if (b >= 0x30 && b <= 0x39 || b >= 0x41 && b <= 0x5A || b >= 0x61 && b <= 0x7A
            || b = 0x2D || b = 0x2E || b = 0x5F || b = 0x7E)
            out .= Chr(b)
        else
            out .= Format("%{:02X}", b)
    }
    return out
}

JsonUnescape(s) {
    if !InStr(s, "\")
        return s
    out := "", i := 1
    while (j := InStr(s, "\", true, i)) {
        out .= SubStr(s, i, j - i)
        c := SubStr(s, j + 1, 1)
        switch c, true {
            case "n": out .= "`n"
            case "t": out .= "`t"
            case "r": out .= "`r"
            case "b": out .= Chr(8)
            case "f": out .= Chr(12)
            case "u":
                code := Integer("0x" SubStr(s, j + 2, 4)), j += 4
                if (code >= 0xD800 && code <= 0xDBFF && SubStr(s, j + 2, 2) = "\u") {   ; surrogate pair
                    code := 0x10000 + ((code - 0xD800) << 10) + (Integer("0x" SubStr(s, j + 4, 4)) - 0xDC00)
                    j += 6
                }
                out .= Chr(code)
            default: out .= c               ; \"  \\  \/
        }
        i := j + 2
    }
    return out . SubStr(s, i)
}

; Tidy text copied from PDFs: re-join hyphenated words and hard-wrapped lines.
CleanText(s) {
    s := StrReplace(s, "`r`n", "`n")
    s := StrReplace(s, "`r", "`n")
    s := RegExReplace(s, "(\pL)-\n(\p{Ll})", "$1$2")                  ; "sens-\ning" -> "sensing"
    s := RegExReplace(s, "([^.!?:\n])[ \t]*\n(?![ \t]*\n)", "$1 ")    ; line break mid-sentence
    s := RegExReplace(s, "[ \t]*\n(?=[ \t]*[\p{Ll}\d(])", " ")        ; next line starts lowercase
    s := RegExReplace(s, "[ \t\xA0]+", " ")
    s := RegExReplace(s, "\n{3,}", "`n`n")
    return Trim(s, " `t`n")
}

SplitChunks(text, maxLen) {
    chunks := []
    while (StrLen(text) > maxLen) {
        part := SubStr(text, 1, maxLen)
        cut := Max(InStr(part, ". ", true, -1), InStr(part, "`n", true, -1))
        if (cut < maxLen // 2)
            cut := InStr(part, " ", true, -1)
        if (cut < 1)
            cut := maxLen
        chunks.Push(SubStr(text, 1, cut))
        text := SubStr(text, cut + 1)
    }
    if (text != "")
        chunks.Push(text)
    return chunks
}

;------------------------------- Popup ----------------------------------------
ShowPopup(text, label, mx, my) {
    global gPopup, gPopupText
    ClosePopup()
    gPopupText := text
    MonitorGetWorkArea(MonitorAt(mx, my), &L, &T, &R, &B)
    maxH := (B - T) * 0.6
    g := MakePopup(text, label, 0)
    g.Show("Hide AutoSize")
    WinSize(g.Hwnd, &w, &h)
    if (h > maxH) {                         ; very long: use a scrollable box
        g.Destroy()
        g := MakePopup(text, label, Round(maxH))
        g.Show("Hide AutoSize")
        WinSize(g.Hwnd, &w, &h)
    }
    x := Max(L + 4, Min(mx + 16, R - w - 4))
    y := (my + 20 + h <= B) ? my + 20 : Max(T + 4, my - h - 12)
    g.Show("x" x " y" y " NoActivate")
    gPopup := g
}

; All sizes are in physical pixels (-DPIScale), scaled by hand, so they match the
; mouse and monitor coordinates used to place the popup.
MakePopup(text, label, boxH) {
    k := A_ScreenDPI / 96
    g := Gui("+AlwaysOnTop -Caption +ToolWindow +Border -DPIScale")
    g.BackColor := "FFFDF5"
    g.MarginX := Round(14 * k), g.MarginY := Round(10 * k)
    g.SetFont("s" FONT_SIZE " c1F1F1F", FONT_NAME)
    w := Round(POPUP_W * k)
    if boxH
        g.Add("Edit", "w" w " h" boxH " Multi ReadOnly VScroll -E0x200 BackgroundFFFDF5", text)
    else    ; 0x80 = show "&" literally
        g.Add("Text", "w" w " +0x80", text).OnEvent("Click", CopyAndClose)
    g.SetFont("s8 c8C8C8C")
    g.Add("Text", "xm y+" Round(6 * k), label "    ·    click: copy    ·    Esc: close").OnEvent("Click", CopyAndClose)
    return g
}

ClosePopup(*) {
    global gPopup
    if IsObject(gPopup)
        gPopup.Destroy()
    gPopup := ""
}

CopyAndClose(*) {
    A_Clipboard := gPopupText
    ClosePopup()
    ToolTip("Copied")
    SetTimer(() => ToolTip(), -700)
}

WinSize(hwnd, &w, &h) {
    rc := Buffer(16)
    DllCall("GetWindowRect", "Ptr", hwnd, "Ptr", rc)
    w := NumGet(rc, 8, "Int") - NumGet(rc, 0, "Int")
    h := NumGet(rc, 12, "Int") - NumGet(rc, 4, "Int")
}

MonitorAt(x, y) {
    Loop MonitorGetCount() {
        MonitorGet(A_Index, &l, &t, &r, &b)
        if (x >= l && x < r && y >= t && y < b)
            return A_Index
    }
    return MonitorGetPrimary()
}

;------------------------------- Misc -----------------------------------------
OnClip(*) {
    global gClipTick
    gClipTick := A_TickCount
}

ToggleStartup(item, *) {
    SetStartup(!FileExist(STARTUP_LNK))
    if FileExist(STARTUP_LNK)
        A_TrayMenu.Check(item)
    else
        A_TrayMenu.Uncheck(item)
}

; The shortcut runs the AutoHotkey exe with this script, so it also works with a
; portable AutoHotkey (no .ahk file association needed).
SetStartup(on) {
    if on
        FileCreateShortcut(A_AhkPath, STARTUP_LNK, A_ScriptDir, '"' A_ScriptFullPath '" /silent', "QuickTranslate")
    else if FileExist(STARTUP_LNK)
        FileDelete(STARTUP_LNK)
    IniWrite(on ? 1 : 0, INI_FILE, "General", "AutoStart")
}

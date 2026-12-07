#Requires AutoHotkey v2.0
#SingleInstance Force
;==============================================================================
; QuickTranslate: select text in any app, press Ctrl+C twice, get a translation
; popup next to the mouse.
;   - Google Translate: online, almost instant.
;   - TranslateGemma (via Ollama): runs on this PC, works offline and follows
;     glossary.txt. Its result is added to the popup when it is ready.
;==============================================================================

;------------------------------- Settings -------------------------------------
TARGET_LANG   := "vi"     ; translate into this language
REVERSE_LANG  := "en"     ; used when the selection is already in TARGET_LANG ("" = off)
DOUBLE_MS     := 400      ; max gap between the two Ctrl+C presses (ms)
POPUP_W       := 520      ; popup text width (px at 100% display scaling)
FONT_NAME     := "Segoe UI"
FONT_SIZE     := 11
TIMEOUT_S     := 6        ; Google: give up after this many seconds
MAX_CHARS     := 20000    ; longer selections are cut to this length
GT_URL        := "https://translate.googleapis.com/translate_a/single"

OLLAMA_URL    := "http://127.0.0.1:11434"
LOCAL_MODEL   := "translategemma:4b"
LOCAL_KEEP    := "10m"    ; keep the model in memory this long after the last use
LOCAL_PRELOAD := false    ; true: start loading the model at the first Ctrl+C (uses ~3.5 GB RAM)
LOCAL_MAX     := 1500     ; TranslateGemma translates at most this many characters
LOCAL_TIMEOUT := 300      ; seconds
;------------------------------------------------------------------------------

CoordMode("Mouse", "Screen")
STARTUP_LNK   := A_Startup "\QuickTranslate.lnk"
INI_FILE      := A_ScriptDir "\QuickTranslate.ini"
GLOSSARY_FILE := A_ScriptDir "\glossary.txt"
LANG_NAMES    := Map("en", "English", "vi", "Vietnamese")

; One request object for Google = one HTTPS connection kept alive,
; so each translation skips the DNS + TCP + TLS setup.
gHttp := ComObject("WinHttp.WinHttpRequest.5.1")
gHttp.SetTimeouts(3000, 3000, 3000, TIMEOUT_S * 1000)
gWarmPending := false, gWarmStart := 0, gLastNet := 0
gBusy := false, gLastCopy := 0, gClipTick := 0
gPopup := "", gPopupGen := 0, gGen := 0
gCache := Map(), gLocalCache := Map()
gLocalReq := "", gLocalCur := "", gLocalStart := 0, gLocalUsed := 0, gLocalWarm := ""
gGlossary := [], gGlossaryTime := "?"
gLocalOn := IniRead(INI_FILE, "General", "LocalEngine", "1") = "1"

; First run: start with Windows by default (can be turned off from the tray menu).
if (IniRead(INI_FILE, "General", "AutoStart", "") = "")
    SetStartup(true)

A_IconTip := "QuickTranslate: select text, press Ctrl+C twice"
A_TrayMenu.Delete()
A_TrayMenu.Add("TranslateGemma (offline)", ToggleLocal)
A_TrayMenu.Add("Edit glossary", EditGlossary)
A_TrayMenu.Add("Start with Windows", ToggleStartup)
A_TrayMenu.Add()
A_TrayMenu.AddStandard()
if gLocalOn
    A_TrayMenu.Check("TranslateGemma (offline)")
if FileExist(STARTUP_LNK)
    A_TrayMenu.Check("Start with Windows")

OnClipboardChange(OnClip)
SetTimer(Warm, -100)                        ; open the Google connection right away
SetTimer(EnsureOllama, -15000)              ; start Ollama if it is installed but not running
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
    Warm()                                  ; pre-open the Google connection
    WarmLocal()                             ; and start loading TranslateGemma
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
    global gBusy, gGen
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
        text := SubStr(CleanText(A_Clipboard), 1, MAX_CHARS)
        if (text = "")
            return
        cur := {gen: ++gGen, mx: mx, my: my, dir: "", google: "", googleErr: ""
            , gemma: "", gemmaState: "off", gemmaDir: "", gemmaKey: "", gemmaCut: false, gemmaToks: [], shown: false}
        if gLocalOn
            StartLocal(cur, text)           ; runs in the background
        try {
            r := Translate(text)
            cur.google := r.text, cur.dir := r.from " → " r.to
        } catch as e {
            cur.googleErr := e.Message
        }
        if (cur.google = "" && cur.gemmaState = "pending")
            ToolTip("Translating offline…")  ; no internet: wait for TranslateGemma
        else
            Render(cur)
    } finally {
        gBusy := false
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

;------------------------------- TranslateGemma (Ollama) ----------------------
StartLocal(cur, text) {
    global gLocalReq, gLocalCur, gLocalStart, gLocalUsed
    LoadGlossary()
    key := gGlossaryTime "|" text
    cur.gemmaKey := key, cur.gemmaCut := StrLen(text) > LOCAL_MAX
    if gLocalCache.Has(key) {
        c := gLocalCache[key]
        cur.gemma := c.text, cur.gemmaDir := c.dir, cur.gemmaState := "done"
        return
    }
    if IsObject(gLocalReq)                  ; a newer selection replaces an unfinished one
        try gLocalReq.Abort()
    try {
        gLocalReq := LocalRequest(text, &sl, &tl, &toks)
        cur.src := text, cur.gemmaToks := toks, cur.gemmaMode := "raw"
    } catch as e {
        gLocalReq := ""
        cur.gemma := LocalError(e), cur.gemmaState := "error"
        return
    }
    cur.gemmaDir := sl " → " tl, cur.gemmaState := "pending"
    gLocalCur := cur, gLocalStart := A_TickCount, gLocalUsed := A_TickCount
    SetTimer(PollLocal, 100)
}

PollLocal() {
    global gLocalReq, gLocalUsed, gLocalStart
    Critical
    req := gLocalReq, cur := gLocalCur
    if !IsObject(req) {
        SetTimer(PollLocal, 0)
        return
    }
    try {
        if !req.WaitForResponse(0) {
            if (A_TickCount - gLocalStart < LOCAL_TIMEOUT * 1000)
                return                      ; still translating
            req.Abort()
            throw Error("timed out")
        }
        out := LocalResult(req, cur.gemmaToks)
        if (cur.gemmaMode = "raw" && !HasTerms(out, cur.gemmaToks)) {
            ; TranslateGemma reworded a glossary term: translate again with placeholders.
            gLocalReq := LocalRequest(cur.src, &sl, &tl, &toks, "token")
            cur.gemmaToks := toks, cur.gemmaMode := "token", gLocalStart := A_TickCount
            return
        }
        cur.gemma := out, cur.gemmaState := "done"
        if (gLocalCache.Count > 300)
            gLocalCache.Clear()
        gLocalCache[cur.gemmaKey] := {text: cur.gemma, dir: cur.gemmaDir}
    } catch as e {
        cur.gemma := LocalError(e), cur.gemmaState := "error"
    }
    gLocalReq := "", gLocalUsed := A_TickCount
    SetTimer(PollLocal, 0)
    ; Update the popup if it still shows this selection (or show it now when offline).
    if (cur.gen = gGen && (!cur.shown || (IsObject(gPopup) && gPopupGen = cur.gen)))
        Render(cur)
}

; Sends the selection to TranslateGemma; returns the (asynchronous) request.
; toks receives the glossary wording expected in the translation (see ApplyGlossary).
LocalRequest(text, &sl, &tl, &toks, mode := "raw") {
    sl := IsVietnamese(text) ? "vi" : "en"
    tl := (sl = TARGET_LANG) ? (REVERSE_LANG != "" ? REVERSE_LANG : "en") : TARGET_LANG
    toks := []
    prompt := GemmaPrompt(ApplyGlossary(SubStr(text, 1, LOCAL_MAX), sl, toks, mode), sl, tl)
    body := '{"model":' JsonStr(LOCAL_MODEL) ',"stream":false,"keep_alive":' JsonStr(LOCAL_KEEP)
        . ',"options":{"temperature":0,"num_ctx":4096}'
        . ',"messages":[{"role":"user","content":' JsonStr(prompt) '}]}'
    req := ComObject("WinHttp.WinHttpRequest.5.1")
    req.SetTimeouts(2000, 2000, 10000, LOCAL_TIMEOUT * 1000)
    req.Open("POST", OLLAMA_URL "/api/chat", true)
    req.SetRequestHeader("Content-Type", "application/json; charset=utf-8")
    req.Send(Utf8Array(body))
    return req
}

LocalResult(req, toks) {
    json := Utf8Body(req)
    if (req.Status != 200)
        throw Error(RegExMatch(json, '"error"\s*:\s*"((?:[^"\\]++|\\.)*+)"', &m)
            ? JsonUnescape(m[1]) : "Ollama returned HTTP " req.Status)
    if !RegExMatch(json, '"content"\s*:\s*"((?:[^"\\]++|\\.)*+)"', &m)
        throw Error("unexpected reply from Ollama")
    out := Trim(JsonUnescape(m[1]), " `t`r`n")
    if (out = "")
        throw Error("empty reply")
    return RestoreTerms(out, toks)
}

LocalError(e) {
    if (InStr(e.Message, "80072EFD") || InStr(e.Message, "80072EE7"))
        return "Not running. Start Ollama, then try again."
    return e.Message
}

; TranslateGemma's own prompt format (the two blank lines matter).
GemmaPrompt(text, sl, tl) {
    s := LANG_NAMES.Has(sl) ? LANG_NAMES[sl] : sl
    t := LANG_NAMES.Has(tl) ? LANG_NAMES[tl] : tl
    return "You are a professional " s " (" sl ") to " t " (" tl ") translator. Your goal is to accurately convey the meaning and nuances of the original " s " text while adhering to " t " grammar, vocabulary, and cultural sensitivities.`n"
        . "Produce only the " t " translation, without any additional explanations or commentary. Please translate the following " s " text into " t ":`n`n`n" text
}

; Load the model at the first Ctrl+C, so it is ready by the second one.
WarmLocal() {
    global gLocalUsed, gLocalWarm
    if (!gLocalOn || !LOCAL_PRELOAD || IsObject(gLocalReq)
        || (gLocalUsed && A_TickCount - gLocalUsed < 20 * 60000))
        return
    gLocalUsed := A_TickCount
    try {
        gLocalWarm := ComObject("WinHttp.WinHttpRequest.5.1")
        gLocalWarm.Open("POST", OLLAMA_URL "/api/generate", true)
        gLocalWarm.SetRequestHeader("Content-Type", "application/json")
        gLocalWarm.Send('{"model":' JsonStr(LOCAL_MODEL) ',"keep_alive":' JsonStr(LOCAL_KEEP) '}')
    }
}

EnsureOllama() {
    if !gLocalOn
        return
    try {
        req := ComObject("WinHttp.WinHttpRequest.5.1")
        req.SetTimeouts(1000, 1000, 1000, 3000)
        req.Open("GET", OLLAMA_URL "/api/version", false)
        req.Send()
        return                              ; already running
    }
    app := EnvGet("LOCALAPPDATA") "\Programs\Ollama\ollama app.exe"
    if FileExist(app)
        try Run('"' app '"')
}

IsVietnamese(s) {
    s := StrLower(s)
    RegExReplace(s, "[àáạảãâầấậẩẫăằắặẳẵèéẹẻẽêềếệểễìíịỉĩòóọỏõôồốộổỗơờớợởỡùúụủũưừứựửữỳýỵỷỹđ\x{0300}-\x{031B}\x{0323}]", "", &marks)
    RegExReplace(s, "\pL", "", &letters)
    return marks >= 3 && marks * 20 >= letters
}

;------------------------------- Glossary -------------------------------------
; glossary.txt: one entry per line,  English term = thuật ngữ tiếng Việt
; Two ways to make TranslateGemma use your wording (tested on this PC):
;   "raw":   the glossary wording is written into the source text before
;            translating. Best grammar, but the model sometimes rewords a term.
;   "token": each term becomes a placeholder (QTT1, QTT2…) that the model copies
;            through and that is then replaced by your wording. The terms are
;            always kept, but adjacent terms can come out in the wrong order.
; QuickTranslate uses "raw" and repeats the translation with "token" only when a
; glossary term is missing from the result.
LoadGlossary() {
    global gGlossary, gGlossaryTime
    t := FileExist(GLOSSARY_FILE) ? FileGetTime(GLOSSARY_FILE) : ""
    if (t = gGlossaryTime)
        return
    gGlossaryTime := t, gGlossary := []
    if (t = "")
        return
    Loop Parse FileRead(GLOSSARY_FILE, "UTF-8"), "`n", "`r" {
        line := Trim(A_LoopField)
        if (line = "" || SubStr(line, 1, 1) = "#" || !(p := InStr(line, "=")))
            continue
        e := {en: Trim(SubStr(line, 1, p - 1)), vi: Trim(SubStr(line, p + 1))}
        if (e.en = "" || e.vi = "")
            continue
        i := 1                              ; longer terms first
        while (i <= gGlossary.Length && StrLen(gGlossary[i].en) >= StrLen(e.en))
            i++
        gGlossary.InsertAt(i, e)
    }
}

ApplyGlossary(text, sl, toks, mode := "raw") {
    LoadGlossary()
    for e in gGlossary {
        src := (sl = "vi") ? e.vi : e.en
        dst := (sl = "vi") ? e.en : e.vi
        tail := (sl != "vi" && RegExMatch(src, "\pL$")) ? "(?:e?s)?" : ""   ; plural forms
        pat := "i)(?<![\pL\pN])" RegExEscape(src) tail "(?![\pL\pN])"
        if !RegExMatch(text, pat)
            continue
        toks.Push(dst)
        text := RegExReplace(text, pat, mode = "token" ? "QTT" toks.Length : StrReplace(dst, "$", "$$"))
    }
    return text
}

HasTerms(out, toks) {
    for d in toks
        if !InStr(out, d, "Locale")
            return false
    return true
}

; Puts the glossary wording back in place of the placeholders.
RestoreTerms(out, toks) {
    for i, d in toks {
        cap := StrUpper(SubStr(d, 1, 1)) SubStr(d, 2)        ; at the start of a sentence
        out := RegExReplace(out, "i)(^|[.!?]\s+)QTT\s*" i "(?!\d)", "$1" StrReplace(cap, "$", "$$"))
        out := RegExReplace(out, "i)QTT\s*" i "(?!\d)", StrReplace(d, "$", "$$"))
    }
    return out
}

RegExEscape(s) => RegExReplace(s, "[\\.*?+\[\]{}()|^$]", "\$0")

EditGlossary(*) {
    if !FileExist(GLOSSARY_FILE)
        FileAppend("# One entry per line:  English term = thuật ngữ tiếng Việt`n", GLOSSARY_FILE, "UTF-8")
    Run('notepad.exe "' GLOSSARY_FILE '"')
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

; UTF-8 bytes of a string as a SAFEARRAY, for request bodies.
Utf8Array(str) {
    buf := Buffer(StrPut(str, "UTF-8"))
    n := StrPut(str, buf, "UTF-8") - 1
    arr := ComObjArray(0x11, n)             ; VT_UI1
    DllCall("RtlMoveMemory", "Ptr", NumGet(ComObjValue(arr), 8 + A_PtrSize, "Ptr"), "Ptr", buf, "Ptr", n)
    return arr
}

JsonStr(s) {
    s := StrReplace(s, "\", "\\")
    s := StrReplace(s, '"', '\"')
    s := StrReplace(s, "`r", "\r")
    s := StrReplace(s, "`n", "\n")
    s := StrReplace(s, "`t", "\t")
    while RegExMatch(s, "[\x01-\x1F]", &m)
        s := StrReplace(s, m[0], Format("\u{:04X}", Ord(m[0])))
    return '"' s '"'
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
Render(cur) {
    global gPopupGen
    Critical
    ToolTip()
    secs := []
    gemmaOn := cur.gemmaState != "off"
    if (cur.google != "")
        secs.Push({title: gemmaOn ? "Google" : "", text: cur.google, dim: false})
    else if !gemmaOn
        secs.Push({title: "", text: "Could not translate: " cur.googleErr, dim: false})
    if gemmaOn {
        title := "TranslateGemma · on this PC" (cur.gemmaCut ? " · first " LOCAL_MAX " characters" : "")
        switch cur.gemmaState {
            case "pending": secs.Push({title: title, text: "translating…", dim: true})
            case "done":    secs.Push({title: title, text: cur.gemma, dim: false})
            default:        secs.Push({title: title, text: cur.gemma, dim: true})
        }
    }
    foot := cur.dir != "" ? cur.dir : cur.gemmaDir
    if (cur.google = "" && gemmaOn)
        foot .= (foot != "" ? "    ·    " : "") "Google unavailable"
    foot .= (foot != "" ? "    ·    " : "") "click a translation to copy    ·    Esc: close"
    ShowPopup(secs, foot, cur.mx, cur.my)
    cur.shown := true
    gPopupGen := cur.gen
}

ShowPopup(secs, foot, mx, my) {
    global gPopup
    ClosePopup()
    MonitorGetWorkArea(MonitorAt(mx, my), &L, &T, &R, &B)
    maxH := (B - T) * 0.6
    g := MakePopup(secs, foot, 0)
    g.Show("Hide AutoSize")
    WinSize(g.Hwnd, &w, &h)
    if (h > maxH) {                         ; very long: use scrollable boxes
        g.Destroy()
        g := MakePopup(secs, foot, Round(maxH / secs.Length))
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
MakePopup(secs, foot, boxH) {
    k := A_ScreenDPI / 96
    g := Gui("+AlwaysOnTop -Caption +ToolWindow +Border -DPIScale")
    g.BackColor := "FFFDF5"
    g.MarginX := Round(14 * k), g.MarginY := Round(10 * k)
    w := Round(POPUP_W * k)
    for i, s in secs {
        gap := i > 1 ? " y+" Round(10 * k) : ""
        if (s.title != "") {
            g.SetFont("s8 c8C8C8C norm", FONT_NAME)
            g.Add("Text", "xm" gap, s.title)
            gap := " y+" Round(2 * k)
        }
        g.SetFont("s" FONT_SIZE (s.dim ? " c8C8C8C" : " c1F1F1F") " norm", FONT_NAME)
        if boxH
            g.Add("Edit", "xm w" w gap " h" boxH " Multi ReadOnly VScroll -E0x200 BackgroundFFFDF5", s.text)
        else {
            ctl := g.Add("Text", "xm w" w gap " +0x80", s.text)     ; 0x80 = show "&" literally
            if !s.dim
                ctl.OnEvent("Click", Copier(s.text))
        }
    }
    g.SetFont("s8 c8C8C8C norm", FONT_NAME)
    g.Add("Text", "xm y+" Round(8 * k), foot)
    return g
}

Copier(text) => (*) => CopyAndClose(text)

ClosePopup(*) {
    global gPopup
    if IsObject(gPopup)
        gPopup.Destroy()
    gPopup := ""
}

CopyAndClose(text) {
    A_Clipboard := text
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

ToggleLocal(item, *) {
    global gLocalOn
    gLocalOn := !gLocalOn
    IniWrite(gLocalOn ? 1 : 0, INI_FILE, "General", "LocalEngine")
    if gLocalOn
        A_TrayMenu.Check(item)
    else
        A_TrayMenu.Uncheck(item)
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

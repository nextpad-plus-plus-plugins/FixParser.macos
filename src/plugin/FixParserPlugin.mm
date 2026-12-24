// FixParserPlugin.mm — FixParser for Nextpad++, macOS plugin shell.
// Original Windows plugin: GPL-2.0 (see LICENSE). Core parser unchanged;
// shell ported from src/plugin/PluginDefinition.cpp.
//
// Behavior:
//   * SCN_DWELLSTART: hover a FIX line → compact calltip quickview.
//   * SCN_DOUBLECLICK (host 1.1.5+) / "Inspect FIX message at caret" (every
//     host): open the dockable inspector on that line; double-clicking the
//     same line again returns to hover-only mode.
//   * "Pretty-print FIX log": reformat the whole buffer, one message per
//     line, pipe-delimited, as a single undo action.
//
// Host gating / fleet rules:
//   * SCN_DOUBLECLICK is not forwarded by 1.1.4 — the menu command covers it
//     there; nothing else is version-dependent.
//   * Dwell is a SHARED fleet resource (FoldTail/ColorPicker/ImagePreview also
//     use it): tighten-only — lower the dwell time to 300 ms only if the
//     current value is higher, never raise or reset it; re-applied per view on
//     NPPN_BUFFERACTIVATED because editor views are per-tab on macOS.
//   * The calltip is cancelled on DWELLEND only when WE showed it, so another
//     plugin's calltip is never stomped (upstream cancelled unconditionally).
//   * Panel via NPPM_DMM_REGISTERPANEL + NPPM_DMM_SETPANELINFO (restore
//     metadata), NO dock-side hint — the fleet standard.

#include "NppPluginInterfaceMac.h"
#include "Scintilla.h"
#import <Cocoa/Cocoa.h>

#include <dlfcn.h>
#include <map>
#include <memory>
#include <string>

#include "DelimiterNormalizer.h"
#include "DictionaryCache.h"
#include "FieldRenderer.h"
#include "FixParser.h"
#include "MessageFramer.h"
#include "ParseResult.h"
#include "PrettyPrinter.h"
#import "FixPanelMac.h"

using namespace fixparser;

static const char *PLUGIN_NAME = "FIX Parser";
static const int nbFunc = 5;

NppData  nppData;
FuncItem funcItem[nbFunc];

namespace {

FixPanelMacController *g_panel = nil;
intptr_t g_panelHandle = 0;
bool g_panelShown = false;
bool g_tipShown = false;
std::unique_ptr<DictionaryCache> g_dictCache;

struct DocState {
    int mode = 1;        // 1 = hover, 2 = dock
    int activeRow = -1;  // line that last updated the dock
};
std::map<intptr_t, DocState> g_docState;

constexpr int kDwellMs = 300;

// --- host helpers -----------------------------------------------------------

intptr_t npp(uint32_t msg, uintptr_t w = 0, intptr_t l = 0) {
    return nppData._sendMessage(nppData._nppHandle, msg, w, l);
}

NppHandle currentScintilla() {
    int which = -1;
    npp(NPPM_GETCURRENTSCINTILLA, 0, (intptr_t)&which);
    if (which == 0) return nppData._scintillaMainHandle;
    if (which == 1) return nppData._scintillaSecondHandle;
    return 0;
}

intptr_t sci(NppHandle h, uint32_t msg, uintptr_t w = 0, intptr_t l = 0) {
    return nppData._sendMessage(h, msg, w, l);
}

intptr_t currentBufferId() {
    return npp(NPPM_GETCURRENTBUFFERID);
}

std::string lineTextUtf8(NppHandle h, intptr_t line) {
    intptr_t len = sci(h, SCI_LINELENGTH, (uintptr_t)line);
    if (len <= 0) return std::string();
    std::string s((size_t)len, '\0');
    sci(h, SCI_GETLINE, (uintptr_t)line, (intptr_t)s.data());
    while (!s.empty() && (s.back() == '\n' || s.back() == '\r')) s.pop_back();
    return s;
}

std::string moduleDirUtf8() {
    Dl_info info;
    if (dladdr((const void *)&PLUGIN_NAME, &info) && info.dli_fname) {
        std::string p(info.dli_fname);
        size_t slash = p.find_last_of('/');
        if (slash != std::string::npos) p.resize(slash);
        return p;
    }
    return std::string();
}

DictionaryCache *dictCache() {
    if (!g_dictCache)
        g_dictCache = std::make_unique<DictionaryCache>(moduleDirUtf8() + "/dictionaries");
    return g_dictCache.get();
}

std::string fieldValue(const ParseResult &r, int tag) {
    for (const auto *vec : {&r.header, &r.body, &r.trailer})
        for (const auto &f : *vec)
            if (f.tag == tag) return f.value;
    return std::string();
}

bool isAdminMsgType(const std::string &m) {
    return m == "0" || m == "1" || m == "2" || m == "3" || m == "4" || m == "5" || m == "A";
}

ParseResult parseLine(const std::string &line) {
    ParseResult r = FixParser::parse(line, nullptr);
    if (!r.isFix) return r;
    std::string applVerId = fieldValue(r, 1128);
    const Dictionary *d =
        dictCache()->forMessage(r.beginString, applVerId, isAdminMsgType(r.msgType));
    if (d) r = FixParser::parse(line, d);
    return r;
}

std::string makeHistoryLabel(intptr_t line, const ParseResult &r) {
    std::string label = "Line " + std::to_string(line + 1) + ": 35=" + r.msgType;
    if (!r.msgTypeName.empty())
        label += " " + r.msgTypeName;
    return label;
}

void ensurePanelRegistered() {
    if (g_panelHandle)
        return;
    if (!g_panel)
        g_panel = [[FixPanelMacController alloc] init];
    g_panelHandle = npp(NPPM_DMM_REGISTERPANEL, (uintptr_t)g_panel.rootView,
                        (intptr_t)"FIX Parser");
    if (g_panelHandle) {
        NppPanelInfo info{};
        info.moduleName = "FixParser";
        info.cmdIndex = 1;   // "Show FIX Parser panel"
        npp(NPPM_DMM_SETPANELINFO, (uintptr_t)g_panelHandle, (intptr_t)&info);
    }
}

void panelShow(bool show) {
    ensurePanelRegistered();
    if (!g_panelHandle)
        return;
    npp(show ? NPPM_DMM_SHOWPANEL : NPPM_DMM_HIDEPANEL, (uintptr_t)g_panelHandle);
    g_panelShown = show;
}

// Tighten-only shared dwell (fleet doctrine): lower to kDwellMs when the
// current value is higher (SC_TIME_FOREVER included); never raise or reset.
void tightenDwell() {
    for (NppHandle h : {nppData._scintillaMainHandle, nppData._scintillaSecondHandle}) {
        if (!h) continue;
        intptr_t cur = sci(h, SCI_GETMOUSEDWELLTIME);
        if (cur > kDwellMs)
            sci(h, SCI_SETMOUSEDWELLTIME, kDwellMs);
    }
}

// --- interaction ------------------------------------------------------------

void onDwellStart(SCNotification *n) {
    NppHandle h = currentScintilla();
    if (!h) return;
    intptr_t pos = n->position;
    if (pos < 0) return;
    intptr_t line = sci(h, SCI_LINEFROMPOSITION, (uintptr_t)pos);
    ParseResult r = parseLine(lineTextUtf8(h, line));
    if (!r.isFix)
        return;   // not ours: leave other plugins' calltips alone
    std::string tip = FieldRenderer::toCalltip(r);
    sci(h, SCI_CALLTIPSHOW, (uintptr_t)pos, (intptr_t)tip.c_str());
    g_tipShown = true;
}

void onDwellEnd() {
    if (!g_tipShown) return;
    NppHandle h = currentScintilla();
    if (h) sci(h, SCI_CALLTIPCANCEL);
    g_tipShown = false;
}

// Shared by SCN_DOUBLECLICK (1.1.5+) and the menu command (every host).
void inspectLine(intptr_t line) {
    NppHandle h = currentScintilla();
    if (!h) return;
    ParseResult r = parseLine(lineTextUtf8(h, line));
    if (!r.isFix) return;

    DocState &st = g_docState[currentBufferId()];
    if (st.mode == 2 && st.activeRow == (int)line) {
        panelShow(false);          // exit Mode 2
        st.mode = 1;
        st.activeRow = -1;
        return;
    }

    ensurePanelRegistered();
    @autoreleasepool {
        [g_panel showParse:r label:makeHistoryLabel(line, r)];
    }
    panelShow(true);
    st.mode = 2;
    st.activeRow = (int)line;
}

void onDoubleClick(SCNotification *n) {
    NppHandle h = currentScintilla();
    if (!h) return;
    intptr_t line = n->line;
    if (line < 0) line = sci(h, SCI_LINEFROMPOSITION, (uintptr_t)n->position);
    inspectLine(line);
}

// --- commands ---------------------------------------------------------------

void alertInfo(NSString *text) {
    NSAlert *a = [[NSAlert alloc] init];
    a.alertStyle = NSAlertStyleInformational;
    a.messageText = @"FIX Parser";
    a.informativeText = text;
    [a addButtonWithTitle:@"OK"];
    [a runModal];
}

void cmdPrettyPrint() {
    @autoreleasepool {
        NppHandle h = currentScintilla();
        if (!h) return;

        // Scintilla is always UTF-8 on macOS; the guard is kept for parity.
        intptr_t cp = sci(h, SCI_GETCODEPAGE);
        if (cp != SC_CP_UTF8 && cp != 0) {
            alertInfo(@"Unsupported buffer encoding. Save as UTF-8 and retry.");
            return;
        }

        const char *doc = (const char *)sci(h, SCI_GETCHARACTERPOINTER);
        intptr_t len = sci(h, SCI_GETLENGTH);
        if (!doc || len <= 0) return;

        std::string_view raw(doc, (size_t)len);
        NormalizedFix norm = DelimiterNormalizer::normalize(raw);

        if (norm.confidence == DetectionConfidence::None) {
            alertInfo(@"No FIX field delimiter detected in this buffer.");
            return;
        }
        if (norm.confidence == DetectionConfidence::Ambiguous) {
            NSAlert *a = [[NSAlert alloc] init];
            a.alertStyle = NSAlertStyleInformational;
            a.messageText = @"FIX Parser";
            a.informativeText = @"Delimiter detection is ambiguous. Continue with the best guess?";
            [a addButtonWithTitle:@"OK"];
            [a addButtonWithTitle:@"Cancel"];
            if ([a runModal] != NSAlertFirstButtonReturn) return;
        }

        auto bounds = MessageFramer::findBoundaries(norm.canonical);
        if (bounds.empty()) {
            alertInfo(@"No FIX messages found.");
            return;
        }

        intptr_t eolMode = sci(h, SCI_GETEOLMODE);
        const char *eol = (eolMode == SC_EOL_CRLF) ? "\r\n"
                        : (eolMode == SC_EOL_CR)   ? "\r" : "\n";

        std::string out;
        for (size_t i = 0; i < bounds.size(); ++i) {
            if (i > 0) out += eol;
            std::string_view msg(norm.canonical.data() + bounds[i].start,
                                 bounds[i].end - bounds[i].start);
            out += PrettyPrinter::formatOne(msg, OutputStyle::PipePerLine);
        }

        sci(h, SCI_BEGINUNDOACTION);
        sci(h, SCI_SETTARGETSTART, 0);
        sci(h, SCI_SETTARGETEND, (uintptr_t)len);
        sci(h, SCI_REPLACETARGET, out.size(), (intptr_t)out.c_str());
        sci(h, SCI_ENDUNDOACTION);
    }
}

void cmdTogglePanel() {
    panelShow(!g_panelShown);
}

void cmdInspectAtCaret() {
    NppHandle h = currentScintilla();
    if (!h) return;
    intptr_t line = sci(h, SCI_LINEFROMPOSITION, (uintptr_t)sci(h, SCI_GETCURRENTPOS));
    inspectLine(line);
}

void cmdAbout() {
    @autoreleasepool {
        alertInfo(@"FixParser for Nextpad++ v1.0.0\n"
                  @"Pretty-print and inspect FIX protocol messages.\n\n"
                  @"Hover a FIX line for a quickview; double-click it\n"
                  @"(Nextpad++ 1.1.5+) or use \"Inspect FIX message at caret\"\n"
                  @"to open the field inspector panel.\n\n"
                  @"GPL-2.0. Dictionaries: QuickFIX (QuickFIX Software License).\n"
                  @"macOS port of the FixParser Notepad++ plugin.");
    }
}

} // namespace

// --- exports -----------------------------------------------------------------

extern "C" NPP_EXPORT void setInfo(NppData data) {
    nppData = data;
    memset(funcItem, 0, sizeof(funcItem));

    strncpy(funcItem[0]._itemName, "Pretty-print FIX log", NPP_MENU_ITEM_SIZE - 1);
    funcItem[0]._pFunc = cmdPrettyPrint;

    strncpy(funcItem[1]._itemName, "Show FIX Parser panel", NPP_MENU_ITEM_SIZE - 1);
    funcItem[1]._pFunc = cmdTogglePanel;

    strncpy(funcItem[2]._itemName, "Inspect FIX message at caret", NPP_MENU_ITEM_SIZE - 1);
    funcItem[2]._pFunc = cmdInspectAtCaret;

    funcItem[3]._itemName[0] = '\0';   // separator
    funcItem[3]._pFunc = nullptr;

    strncpy(funcItem[4]._itemName, "About...", NPP_MENU_ITEM_SIZE - 1);
    funcItem[4]._pFunc = cmdAbout;
}

extern "C" NPP_EXPORT const char *getName() { return PLUGIN_NAME; }

extern "C" NPP_EXPORT FuncItem *getFuncsArray(int *nbF) { *nbF = nbFunc; return funcItem; }

extern "C" NPP_EXPORT void beNotified(SCNotification *n) {
    if (!n) return;
    switch (n->nmhdr.code) {
        case NPPN_READY:
            tightenDwell();
            break;
        case NPPN_BUFFERACTIVATED:
            // Editor views are per-tab on macOS: re-tighten on each activation
            // so new tabs get the dwell time too.
            tightenDwell();
            break;
        case SCN_DWELLSTART:
            onDwellStart(n);
            break;
        case SCN_DWELLEND:
            onDwellEnd();
            break;
        case SCN_DOUBLECLICK:
            onDoubleClick(n);
            break;
        default:
            break;
    }
}

extern "C" NPP_EXPORT intptr_t messageProc(uint32_t m, uintptr_t w, intptr_t l) {
    (void)m; (void)w; (void)l;
    return 1;
}

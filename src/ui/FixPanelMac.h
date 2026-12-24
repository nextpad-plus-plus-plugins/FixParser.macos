// FixPanelMac.h — the dockable FIX inspector panel, macOS edition.
// Replaces the Win32 FixPanel (ListBox history + TreeView fields) with an
// NSSplitView holding an NSTableView (history, newest first) above an
// NSOutlineView (field tree: Header/Body/Trailer/Diagnostics sections).
// Plain AppKit controls follow the host light/dark theme by themselves.
#pragma once

#import <Cocoa/Cocoa.h>
#include "ParseResult.h"
#include <string>

@interface FixPanelMacController : NSObject
// The view to hand to NPPM_DMM_REGISTERPANEL. Created lazily on first access.
@property(nonatomic, readonly) NSView *rootView;

// Show a parse and push it onto the history (newest first, capped at 100).
- (void)showParse:(const fixparser::ParseResult &)result label:(const std::string &)label;
@end

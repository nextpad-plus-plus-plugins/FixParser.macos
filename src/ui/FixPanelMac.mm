// FixPanelMac.mm — see FixPanelMac.h.
#import "FixPanelMac.h"

#include "FieldRenderer.h"

#include <vector>

using fixparser::ParseResult;
using fixparser::ParsedField;
using fixparser::FieldRenderer;

// ── outline model node ───────────────────────────────────────────────────────
@interface FPNode : NSObject
@property(nonatomic, copy) NSString *title;
@property(nonatomic, strong) NSArray<FPNode *> *children;   // nil for leaves
@end
@implementation FPNode
@end

static FPNode *leaf(NSString *title) {
    FPNode *n = [FPNode new];
    n.title = title;
    return n;
}

static FPNode *section(NSString *title, const std::vector<ParsedField> &fields) {
    NSMutableArray<FPNode *> *kids = [NSMutableArray array];
    for (const auto &f : fields)
        [kids addObject:leaf([NSString stringWithUTF8String:FieldRenderer::formatField(f).c_str()])];
    FPNode *n = [FPNode new];
    n.title = title;
    n.children = kids;
    return n;
}

// ── panel controller ─────────────────────────────────────────────────────────
@interface FixPanelMacController () <NSTableViewDataSource, NSTableViewDelegate,
                                     NSOutlineViewDataSource, NSOutlineViewDelegate>
@end

@implementation FixPanelMacController {
    NSView *_root;
    NSTableView *_historyTable;
    NSOutlineView *_tree;
    NSMutableArray<NSString *> *_historyLabels;      // index 0 == newest
    std::vector<ParseResult> _historyResults;        // parallel to labels
    NSArray<FPNode *> *_treeRoots;
}

static const NSUInteger kMaxHistory = 100;

- (instancetype)init {
    if ((self = [super init])) {
        _historyLabels = [NSMutableArray array];
        _treeRoots = @[];
    }
    return self;
}

- (NSView *)rootView {
    if (_root)
        return _root;

    NSSplitView *split = [[NSSplitView alloc] initWithFrame:NSMakeRect(0, 0, 320, 480)];
    split.vertical = NO;
    split.dividerStyle = NSSplitViewDividerStyleThin;
    split.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;

    // History (top).
    NSScrollView *histScroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, 320, 120)];
    histScroll.hasVerticalScroller = YES;
    _historyTable = [[NSTableView alloc] initWithFrame:histScroll.bounds];
    NSTableColumn *col = [[NSTableColumn alloc] initWithIdentifier:@"label"];
    col.resizingMask = NSTableColumnAutoresizingMask;
    [_historyTable addTableColumn:col];
    _historyTable.headerView = nil;
    _historyTable.allowsMultipleSelection = NO;
    _historyTable.dataSource = self;
    _historyTable.delegate = self;
    if (@available(macOS 11.0, *))
        _historyTable.style = NSTableViewStyleFullWidth;
    histScroll.documentView = _historyTable;

    // Field tree (bottom).
    NSScrollView *treeScroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, 320, 340)];
    treeScroll.hasVerticalScroller = YES;
    treeScroll.hasHorizontalScroller = YES;
    _tree = [[NSOutlineView alloc] initWithFrame:treeScroll.bounds];
    NSTableColumn *tcol = [[NSTableColumn alloc] initWithIdentifier:@"field"];
    tcol.width = 600;
    [_tree addTableColumn:tcol];
    _tree.outlineTableColumn = tcol;
    _tree.headerView = nil;
    _tree.dataSource = self;
    _tree.delegate = self;
    if (@available(macOS 11.0, *))
        _tree.style = NSTableViewStyleFullWidth;
    treeScroll.documentView = _tree;

    [split addSubview:histScroll];
    [split addSubview:treeScroll];
    [split setPosition:120 ofDividerAtIndex:0];

    _root = split;
    return _root;
}

- (void)showParse:(const ParseResult &)result label:(const std::string &)label {
    (void)self.rootView;   // make sure the controls exist
    [_historyLabels insertObject:[NSString stringWithUTF8String:label.c_str()] atIndex:0];
    _historyResults.insert(_historyResults.begin(), result);
    while (_historyLabels.count > kMaxHistory) {
        [_historyLabels removeLastObject];
        _historyResults.pop_back();
    }
    [_historyTable reloadData];
    [_historyTable selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
    [self renderTree:result];
}

- (void)renderTree:(const ParseResult &)result {
    NSMutableArray<FPNode *> *roots = [NSMutableArray array];

    NSMutableString *head = [NSMutableString stringWithString:@"Header"];
    if (!result.msgType.empty()) {
        [head appendFormat:@"  (%s", result.msgType.c_str()];
        if (!result.msgTypeName.empty())
            [head appendFormat:@" %s", result.msgTypeName.c_str()];
        [head appendString:@")"];
    }
    [roots addObject:section(head, result.header)];
    [roots addObject:section(@"Body", result.body)];
    if (!result.trailer.empty())
        [roots addObject:section(@"Trailer", result.trailer)];
    if (!result.diagnostics.empty()) {
        NSMutableArray<FPNode *> *kids = [NSMutableArray array];
        for (const auto &d : result.diagnostics)
            [kids addObject:leaf([NSString stringWithUTF8String:d.message.c_str()])];
        FPNode *diag = [FPNode new];
        diag.title = @"Diagnostics";
        diag.children = kids;
        [roots addObject:diag];
    }

    _treeRoots = roots;
    [_tree reloadData];
    [_tree expandItem:nil expandChildren:YES];
}

// ── history table ──
- (NSInteger)numberOfRowsInTableView:(NSTableView *)tv {
    return (NSInteger)_historyLabels.count;
}

- (NSView *)tableView:(NSTableView *)tv viewForTableColumn:(NSTableColumn *)c row:(NSInteger)row {
    NSTextField *tf = [tv makeViewWithIdentifier:@"histCell" owner:self];
    if (!tf) {
        tf = [NSTextField labelWithString:@""];
        tf.identifier = @"histCell";
        tf.font = [NSFont systemFontOfSize:[NSFont smallSystemFontSize]];
        tf.lineBreakMode = NSLineBreakByTruncatingTail;
    }
    if (row >= 0 && row < (NSInteger)_historyLabels.count)
        tf.stringValue = _historyLabels[(NSUInteger)row];
    return tf;
}

- (void)tableViewSelectionDidChange:(NSNotification *)n {
    NSInteger row = _historyTable.selectedRow;
    if (row >= 0 && row < (NSInteger)_historyResults.size())
        [self renderTree:_historyResults[(size_t)row]];
}

// ── field tree ──
- (NSInteger)outlineView:(NSOutlineView *)ov numberOfChildrenOfItem:(id)item {
    if (!item)
        return (NSInteger)_treeRoots.count;
    return (NSInteger)((FPNode *)item).children.count;
}

- (id)outlineView:(NSOutlineView *)ov child:(NSInteger)index ofItem:(id)item {
    NSArray<FPNode *> *arr = item ? ((FPNode *)item).children : _treeRoots;
    return arr[(NSUInteger)index];
}

- (BOOL)outlineView:(NSOutlineView *)ov isItemExpandable:(id)item {
    return ((FPNode *)item).children != nil;
}

- (NSView *)outlineView:(NSOutlineView *)ov viewForTableColumn:(NSTableColumn *)c item:(id)item {
    NSTextField *tf = [ov makeViewWithIdentifier:@"treeCell" owner:self];
    if (!tf) {
        tf = [NSTextField labelWithString:@""];
        tf.identifier = @"treeCell";
        tf.lineBreakMode = NSLineBreakByClipping;
    }
    FPNode *node = (FPNode *)item;
    tf.stringValue = node.title ?: @"";
    tf.font = node.children
        ? [NSFont boldSystemFontOfSize:[NSFont smallSystemFontSize]]
        : [NSFont monospacedSystemFontOfSize:[NSFont smallSystemFontSize] weight:NSFontWeightRegular];
    return tf;
}
@end

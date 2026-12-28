#import "MBEditorController.h"
#import "MBEditorPreferences.h"
#import "MBMarkdownPreview.h"

@interface MBSharedLinkField : NSTextField
@end

@implementation MBSharedLinkField

- (void) resetCursorRects
{
	[self addCursorRect:self.visibleRect cursor:NSCursor.arrowCursor];
}

@end

@interface MBEditorController ()
@property (strong) MBNotesStore* store;
@property (strong) NSUndoManager* textUndoManager;
@property (strong) MBEditorPreferences* preferences;
@property (strong) NSTextView* preview;
@property (strong) NSArray<NSValue*>* searchMatches;
@property (assign) NSRange selectionAtFirstMatch;
@property (strong) NSButton* closePreviewButton;
@property (strong) NSTextField* emptyLabel;
@property (strong) NSTextField* infoLabel;
@property (strong) NSLayoutConstraint* infoHeight;
@property (strong) NSTextField* sharedLabel;
@property (strong) NSTextField* sharedLink;
@property (strong) NSButton* linkCopyButton;
@property (strong) NSLayoutConstraint* linkHeight;
@property (assign) BOOL updating;
@end

@implementation MBEditorController

- (instancetype) initWithStore:(MBNotesStore *)store
{
	self = [super initWithNibName:nil bundle:nil];
	if (self) {
		_store = store;
		_textUndoManager = [[NSUndoManager alloc] init];
		[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(notesChanged:) name:MBNotesChanged object:store];
		[[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(preferencesChanged:) name:MBEditorPreferencesChanged object:nil];
	}
	return self;
}

- (void) loadView
{
	self.view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 550, 540)];
	NSScrollView* scroll = [[NSScrollView alloc] initWithFrame:self.view.bounds];
	scroll.hasVerticalScroller = YES;
	scroll.automaticallyAdjustsContentInsets = NO;
	scroll.translatesAutoresizingMaskIntoConstraints = NO;
	[self.view addSubview:scroll];

	_textView = [[MBNotesTextView alloc] initWithFrame:NSMakeRect(0, 0, scroll.contentSize.width, scroll.contentSize.height)];
	_textView.verticallyResizable = YES;
	_textView.horizontallyResizable = NO;
	_textView.autoresizingMask = NSViewWidthSizable;
	_textView.minSize = NSMakeSize(0, 0);
	_textView.maxSize = NSMakeSize(CGFLOAT_MAX, CGFLOAT_MAX);
	_textView.textContainer.containerSize = NSMakeSize(scroll.contentSize.width, CGFLOAT_MAX);
	_textView.textContainer.widthTracksTextView = YES;
	_textView.allowsUndo = YES;
	_textView.usesFindBar = YES;
	self.preferences = MBEditorPreferences.current;
	[_textView setupMarkdownWithFontSize:self.preferences.fontSize];
	_textView.delegate = self;
	scroll.documentView = _textView;

	NSScrollView* rendered = [NSTextView scrollableTextView];
	rendered.automaticallyAdjustsContentInsets = NO;
	rendered.translatesAutoresizingMaskIntoConstraints = NO;
	self.preview = rendered.documentView;
	self.preview.editable = NO;
	self.preview.selectable = YES;
	self.preview.usesFindBar = YES;
	[self.preview setAccessibilityLabel:@"Markdown preview"];
	[self.view addSubview:rendered];
	[self applyPreferences];

	self.infoLabel = [NSTextField labelWithString:@""];
	self.infoLabel.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
	self.infoLabel.lineBreakMode = NSLineBreakByTruncatingTail;
	self.closePreviewButton = [NSButton buttonWithTitle:@"Preview" image:[NSImage imageWithSystemSymbolName:@"x.circle.fill" accessibilityDescription:nil] target:self action:@selector(exitPreview:)];
	self.closePreviewButton.imagePosition = NSImageLeft;
	self.closePreviewButton.bordered = NO;
	self.closePreviewButton.font = self.infoLabel.font;
	self.closePreviewButton.toolTip = @"Close Preview (⇧⌘P)";
	[self.closePreviewButton setAccessibilityLabel:@"Close Preview"];
	[self.closePreviewButton setContentCompressionResistancePriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
	NSStackView* infoRow = [NSStackView stackViewWithViews:@[self.closePreviewButton, self.infoLabel]];
	infoRow.alignment = NSLayoutAttributeCenterY;
	infoRow.translatesAutoresizingMaskIntoConstraints = NO;
	[self.view addSubview:infoRow];
	self.infoHeight = [scroll.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor];

	self.sharedLabel = [NSTextField labelWithString:@""];
	self.sharedLabel.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
	self.sharedLabel.textColor = NSColor.secondaryLabelColor;
	[self.sharedLabel setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
	self.sharedLabel.translatesAutoresizingMaskIntoConstraints = NO;
	[self.view addSubview:self.sharedLabel];

	self.sharedLink = [MBSharedLinkField labelWithString:@""];
	self.sharedLink.hidden = YES;
	self.sharedLink.selectable = YES;
	self.sharedLink.font = [NSFont systemFontOfSize:12];
	self.sharedLink.allowsEditingTextAttributes = YES;
	self.sharedLink.usesSingleLineMode = YES;
	self.sharedLink.lineBreakMode = NSLineBreakByTruncatingMiddle;
	[self.sharedLink setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
	self.sharedLink.translatesAutoresizingMaskIntoConstraints = NO;
	self.linkHeight = [self.sharedLink.heightAnchor constraintEqualToConstant:0];
	[self.view addSubview:self.sharedLink];

	self.linkCopyButton = [NSButton buttonWithTitle:@"Copy" target:self action:@selector(copySharedLink:)];
	self.linkCopyButton.controlSize = NSControlSizeMini;
	self.linkCopyButton.toolTip = @"Copy Link";
	self.linkCopyButton.translatesAutoresizingMaskIntoConstraints = NO;
	[self.view addSubview:self.linkCopyButton];

	self.emptyLabel = [NSTextField labelWithString:@"Create a note with ⌘N"];
	self.emptyLabel.font = [NSFont systemFontOfSize:18 weight:NSFontWeightMedium];
	self.emptyLabel.textColor = NSColor.secondaryLabelColor;
	self.emptyLabel.translatesAutoresizingMaskIntoConstraints = NO;
	[self.view addSubview:self.emptyLabel];
	[NSLayoutConstraint activateConstraints:@[
		[infoRow.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:20],
		[infoRow.trailingAnchor constraintLessThanOrEqualToAnchor:self.view.trailingAnchor constant:-20],
		[infoRow.centerYAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:17], self.infoHeight,
		[rendered.topAnchor constraintEqualToAnchor:scroll.topAnchor],
		[rendered.bottomAnchor constraintEqualToAnchor:scroll.bottomAnchor],
		[rendered.leadingAnchor constraintEqualToAnchor:scroll.leadingAnchor],
		[rendered.trailingAnchor constraintEqualToAnchor:scroll.trailingAnchor],
		[scroll.bottomAnchor constraintEqualToAnchor:self.sharedLink.topAnchor],
		[self.sharedLabel.leadingAnchor constraintEqualToAnchor:infoRow.leadingAnchor],
		[self.sharedLabel.firstBaselineAnchor constraintEqualToAnchor:self.sharedLink.firstBaselineAnchor],
		[self.sharedLink.leadingAnchor constraintEqualToAnchor:self.sharedLabel.trailingAnchor constant:5],
		[self.linkCopyButton.leadingAnchor constraintEqualToAnchor:self.sharedLink.trailingAnchor constant:8],
		[self.linkCopyButton.trailingAnchor constraintLessThanOrEqualToAnchor:self.view.trailingAnchor constant:-20],
		[self.linkCopyButton.centerYAnchor constraintEqualToAnchor:self.sharedLabel.centerYAnchor],
		[self.sharedLink.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor], self.linkHeight,
		[scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
		[scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
		[self.emptyLabel.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
		[self.emptyLabel.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor]
	]];
	[self displayNote:YES];
}

- (void) preferencesChanged:(NSNotification *)notification
{
	if (self.isViewLoaded) {
		self.preferences = notification.object;
		[self applyPreferences];
	}
}

- (void) applyPreferences
{
	[self.textView setEditorFont:self.preferences.font lineSpacing:self.preferences.lineSpacing];
	self.view.needsLayout = YES;
	if (self.previewing) {
		[self renderPreview];
	}
}

- (void) viewDidLayout
{
	[super viewDidLayout];
	CGFloat width = self.preferences.editorWidth;
	for (NSTextView* text in @[self.textView, self.preview]) {
		CGFloat margin = width ? MAX(23, floor((text.enclosingScrollView.contentSize.width - width) / 2)) : 23;
		NSSize inset = NSMakeSize(margin, 24);
		if (!NSEqualSizes(text.textContainerInset, inset)) {
			text.textContainerInset = inset;
		}
	}
}

- (void) renderPreview
{
	[self.preview.textStorage setAttributedString:[MBMarkdownPreview render:self.note.text preferences:self.preferences]];
	if (self.searchText.length) {
		[self highlightMatchesIn:self.preview];
	}
}

- (void) setSearchText:(NSString *)searchText
{
	if ([_searchText isEqualToString:searchText] || (!_searchText.length && !searchText.length)) {
		return;
	}
	_searchText = [searchText copy];
	if (self.isViewLoaded) {
		[self highlightMatchesIn:self.textView];
		if (self.previewing || (!searchText.length && self.preview.string.length)) {
			[self highlightMatchesIn:self.preview];
		}
		[self showFirstSearchMatch];
	}
}

- (NSTextView *) activeTextView
{
	return self.previewing ? self.preview : self.textView;
}

- (BOOL) hasSearchMatches
{
	return self.note && !self.note.isDeleted && self.searchMatches.count > 0;
}

- (void) showFirstSearchMatch
{
	if (self.hasSearchMatches) {
		// Reveal the result without moving the user's insertion point.
		NSTextView* view = self.activeTextView;
		self.selectionAtFirstMatch = view.selectedRange;
		[view scrollRangeToVisible:self.searchMatches.firstObject.rangeValue];
	}
}

- (void) findMatchBackwards:(BOOL)backwards
{
	if (!self.hasSearchMatches) {
		return;
	}
	NSTextView* view = self.activeTextView;
	NSRange anchor = view.selectedRange;
	if (NSEqualRanges(anchor, self.selectionAtFirstMatch)) {
		anchor = self.searchMatches.firstObject.rangeValue;
	}
	self.selectionAtFirstMatch = NSMakeRange(NSNotFound, 0);
	NSUInteger index = [self.searchMatches indexOfObjectWithOptions:backwards ? NSEnumerationReverse : 0
		passingTest:^BOOL(NSValue* value, NSUInteger i, BOOL* stop) {
			NSRange match = value.rangeValue;
			return backwards ? NSMaxRange(match) <= anchor.location : match.location >= NSMaxRange(anchor);
		}];
	if (index == NSNotFound) {
		index = backwards ? self.searchMatches.count - 1 : 0;
	}
	NSRange match = self.searchMatches[index].rangeValue;
	view.selectedRange = match;
	[view scrollRangeToVisible:match];
	[view showFindIndicatorForRange:match];
}

- (void) highlightMatchesIn:(NSTextView *)view
{
	// Temporary attributes leave Markdown styling, undo and the selection intact.
	NSString* text = view.string;
	NSRange remaining = NSMakeRange(0, text.length);
	NSLayoutManager* layout = view.layoutManager;
	[layout removeTemporaryAttribute:NSBackgroundColorAttributeName forCharacterRange:remaining];
	BOOL active = view == self.activeTextView;
	if (active) {
		self.searchMatches = nil;
		self.selectionAtFirstMatch = NSMakeRange(NSNotFound, 0);
	}
	if (!self.searchText.length) {
		return;
	}
	NSMutableArray* matches = active ? [NSMutableArray array] : nil;
	NSColor* highlight = [NSColor.systemYellowColor colorWithAlphaComponent:0.42];
	NSLocale* locale = NSLocale.currentLocale;
	while (remaining.length) {
		NSRange match = [text rangeOfString:self.searchText options:NSCaseInsensitiveSearch range:remaining locale:locale];
		if (!match.length) {
			break;
		}
		[layout addTemporaryAttribute:NSBackgroundColorAttributeName value:highlight forCharacterRange:match];
		[matches addObject:[NSValue valueWithRange:match]];
		remaining = NSMakeRange(NSMaxRange(match), text.length - NSMaxRange(match));
	}
	if (active) {
		self.searchMatches = matches;
	}
}

- (void) setPreviewing:(BOOL)previewing
{
	if (_previewing == previewing || (previewing && (!self.note || self.note.isDeleted))) {
		return;
	}
	_previewing = previewing;
	[self displayNote:NO];
	if (previewing) {
		[self renderPreview];
		[self.preview scrollRangeToVisible:NSMakeRange(0, 0)];
	}
	else if (self.searchText.length) {
		[self highlightMatchesIn:self.textView];
	}
	[self focusContent];
	[self showFirstSearchMatch];
}

- (void) focusContent
{
	[self.view.window makeFirstResponder:self.activeTextView];
}

- (void) exitPreview:(id)sender
{
	self.previewing = NO;
}

- (void) viewWillAppear
{
	[super viewWillAppear];
	[self updateWindowBackground];
}

- (void) updateWindowBackground
{
	if (self.view.window.styleMask & NSWindowStyleMaskFullSizeContentView) {
		self.view.window.backgroundColor = self.textView.backgroundColor;
	}
}

- (void) setSelectedNotebookID:(NSNumber *)selectedNotebookID
{
	_selectedNotebookID = selectedNotebookID;
	if (!self.note && self.isViewLoaded) {
		[self displayNote:NO];
	}
}

- (void) setNote:(MBNote *)note
{
	if (_note == note) {
		return;
	}
	_note = note;
	if (self.isViewLoaded) {
		[self displayNote:YES];
	}
}

- (void) notesChanged:(NSNotification *)notification
{
	MBNote* changed = notification.userInfo[@"note"];
	if (self.isViewLoaded && (!self.note || !changed || self.note == changed)) {
		[self displayNote:NO];
	}
}

- (void) displayNote:(BOOL)switched
{
	MBNote* note = self.note;
	if (switched || note.isDeleted) {
		_previewing = NO;
	}
	self.textView.enclosingScrollView.hidden = self.previewing;
	self.preview.enclosingScrollView.hidden = !self.previewing;
	self.closePreviewButton.hidden = !self.previewing;
	NSString* text = note.text ?: @"";
	BOOL changed = ![self.textView.string isEqual:text];
	if (switched || changed) {
		// Each editor keeps its own selection and undo history. Never replay another window's stale ranges.
		self.updating = YES;
		NSRange selection = self.textView.selectedRange;
		[self.textUndoManager removeAllActions];
		self.textView.string = text;
		NSUInteger start = switched ? 0 : MIN(selection.location, text.length);
		self.textView.selectedRange = NSMakeRange(start, switched ? 0 : MIN(selection.length, text.length - start));
		if (switched) {
			[self.textView scrollRangeToVisible:NSMakeRange(0, 0)];
		}
		self.updating = NO;
		if (self.searchText.length) {
			[self highlightMatchesIn:self.textView];
		}
		if (self.previewing) {
			[self renderPreview];
		}
	}
	self.textView.editable = note && !note.isDeleted;
	self.textView.selectable = self.textView.editable;
	// Deleted notes can remain in the store until the server confirms deletion.
	self.emptyLabel.hidden = note != nil || [self.store.notes indexOfObjectPassingTest:^BOOL(MBNote* item, NSUInteger index, BOOL* stop) {
		return !item.isDeleted;
	}] != NSNotFound;
	NSColor* paper = [NSColor colorNamed:@"color_highlight_background"];
	for (NSDictionary* item in self.store.notebooks) {
		if ([item[@"id"] isEqual:note ? note.notebookID : self.selectedNotebookID]) {
			paper = [MBNotebook notebookWithItem:item].paperColor;
			break;
		}
	}
	self.textView.backgroundColor = paper;
	self.textView.enclosingScrollView.backgroundColor = paper;
	self.preview.backgroundColor = paper;
	self.preview.enclosingScrollView.backgroundColor = paper;
	[self updateWindowBackground];
	NSMutableArray* info = [NSMutableArray array];
	NSURL* link = note.sharedLink;
	BOOL shared = note.isShared && !note.isDeleted;
	self.sharedLabel.stringValue = link ? @"Shared •" : @"Shared";
	self.sharedLabel.hidden = !shared;
	self.linkCopyButton.hidden = !link;
	self.linkHeight.constant = shared ? 36 : 0;
	if (switched || ![self.sharedLink.stringValue isEqual:link.absoluteString ?: @""]) {
		self.linkCopyButton.title = @"Copy";
		NSMutableParagraphStyle* style = [NSMutableParagraphStyle new];
		style.lineBreakMode = NSLineBreakByTruncatingMiddle;
		self.sharedLink.attributedStringValue = link ? [[NSAttributedString alloc] initWithString:link.absoluteString
			attributes:@{ NSLinkAttributeName: link, NSCursorAttributeName: NSCursor.arrowCursor,
				NSFontAttributeName: self.sharedLink.font, NSParagraphStyleAttributeName: style }] : [[NSAttributedString alloc] initWithString:@""];
		self.sharedLink.toolTip = link.absoluteString;
		self.sharedLink.hidden = !link;
	}
	if (note.attachedBookISBN.length && note.attachedBookTitle.length) {
		[info addObject:note.attachedBookTitle];
	}
	if (note.hasExternalEdit) {
		[info addObject:@"Edited locally"];
	}
	self.infoLabel.stringValue = [info componentsJoinedByString:@"  ·  "];
	self.infoHeight.constant = self.previewing || info.count ? 34 : 0;
	self.infoLabel.hidden = info.count == 0;
	if (switched) {
		[self showFirstSearchMatch];
	}
}

- (void) copySharedLink:(id)sender
{
	[self copySharedLinkToPasteboard:NSPasteboard.generalPasteboard];
}

- (void) copySharedLinkToPasteboard:(NSPasteboard *)pasteboard
{
	if ([self.class writeLinkForNote:self.note toPasteboard:pasteboard]) {
		self.linkCopyButton.title = @"✓ Copied";
	}
}

+ (BOOL) writeLinkForNote:(MBNote *)note toPasteboard:(NSPasteboard *)pasteboard
{
	NSURL* url = note.sharedLink;
	if (!url) {
		return NO;
	}
	[pasteboard clearContents];
	return [pasteboard setString:url.absoluteString forType:NSPasteboardTypeString];
}

- (NSUndoManager *) undoManagerForTextView:(NSTextView *)textView
{
	return self.textUndoManager;
}

- (void) textDidChange:(NSNotification *)notification
{
	if (!self.updating) {
		if (self.searchText.length) {
			[self highlightMatchesIn:self.textView];
		}
		[self.store editNote:self.note text:self.textView.string];
	}
}

@end

#import "MBEditorController.h"
#import "MBEditorPreferences.h"
#import "MBMarkdownPreview.h"

@interface MBEditorController ()
@property (strong) MBNotesStore* store;
@property (strong) NSUndoManager* textUndoManager;
@property (strong) MBEditorPreferences* preferences;
@property (strong) NSTextView* preview;
@property (strong) NSButton* editButton;
@property (strong) NSTextField* emptyLabel;
@property (strong) NSTextField* infoLabel;
@property (strong) NSLayoutConstraint* infoHeight;
@property (strong) NSLayoutConstraint* infoTrailing;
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
	self.editButton = [NSButton buttonWithTitle:@"Edit" target:self action:@selector(exitPreview:)];
	self.editButton.controlSize = NSControlSizeSmall;
	self.editButton.toolTip = @"Edit Markdown (⇧⌘P)";
	self.editButton.translatesAutoresizingMaskIntoConstraints = NO;
	[self.view addSubview:self.editButton];
	[self applyPreferences];

	self.infoLabel = [NSTextField labelWithString:@""];
	self.infoLabel.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
	self.infoLabel.lineBreakMode = NSLineBreakByTruncatingTail;
	self.infoLabel.translatesAutoresizingMaskIntoConstraints = NO;
	self.infoHeight = [scroll.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor];
	self.infoTrailing = [self.infoLabel.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-20];
	[self.view addSubview:self.infoLabel];

	self.sharedLabel = [NSTextField labelWithString:@""];
	self.sharedLabel.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
	self.sharedLabel.textColor = NSColor.secondaryLabelColor;
	[self.sharedLabel setContentHuggingPriority:NSLayoutPriorityRequired forOrientation:NSLayoutConstraintOrientationHorizontal];
	self.sharedLabel.translatesAutoresizingMaskIntoConstraints = NO;
	[self.view addSubview:self.sharedLabel];

	self.sharedLink = [NSTextField labelWithString:@""];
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

	NSImage* copyImage = [NSImage imageWithSystemSymbolName:@"doc.on.doc" accessibilityDescription:@"Copy Link"];
	self.linkCopyButton = [NSButton buttonWithImage:copyImage target:self action:@selector(copySharedLink:)];
	self.linkCopyButton.controlSize = NSControlSizeSmall;
	self.linkCopyButton.bordered = NO;
	self.linkCopyButton.contentTintColor = NSColor.secondaryLabelColor;
	self.linkCopyButton.toolTip = @"Copy Link";
	self.linkCopyButton.translatesAutoresizingMaskIntoConstraints = NO;
	[self.view addSubview:self.linkCopyButton];

	self.emptyLabel = [NSTextField labelWithString:@"No Note Selected"];
	self.emptyLabel.font = [NSFont systemFontOfSize:18 weight:NSFontWeightMedium];
	self.emptyLabel.textColor = NSColor.secondaryLabelColor;
	self.emptyLabel.translatesAutoresizingMaskIntoConstraints = NO;
	[self.view addSubview:self.emptyLabel];
	[NSLayoutConstraint activateConstraints:@[
		[self.infoLabel.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:20],
		self.infoTrailing,
		[self.infoLabel.centerYAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:17], self.infoHeight,
		[self.editButton.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-20],
		[self.editButton.centerYAnchor constraintEqualToAnchor:self.infoLabel.centerYAnchor],
		[rendered.topAnchor constraintEqualToAnchor:scroll.topAnchor],
		[rendered.bottomAnchor constraintEqualToAnchor:scroll.bottomAnchor],
		[rendered.leadingAnchor constraintEqualToAnchor:scroll.leadingAnchor],
		[rendered.trailingAnchor constraintEqualToAnchor:scroll.trailingAnchor],
		[scroll.bottomAnchor constraintEqualToAnchor:self.sharedLink.topAnchor],
		[self.sharedLabel.leadingAnchor constraintEqualToAnchor:self.infoLabel.leadingAnchor],
		[self.sharedLabel.firstBaselineAnchor constraintEqualToAnchor:self.sharedLink.firstBaselineAnchor],
		[self.sharedLink.leadingAnchor constraintEqualToAnchor:self.sharedLabel.trailingAnchor constant:5],
		[self.linkCopyButton.leadingAnchor constraintEqualToAnchor:self.sharedLink.trailingAnchor constant:3],
		[self.linkCopyButton.trailingAnchor constraintLessThanOrEqualToAnchor:self.view.trailingAnchor constant:-20],
		[self.linkCopyButton.centerYAnchor constraintEqualToAnchor:self.sharedLabel.centerYAnchor],
		[self.linkCopyButton.widthAnchor constraintEqualToConstant:22],
		[self.linkCopyButton.heightAnchor constraintEqualToConstant:22],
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
	[self focusContent];
}

- (void) focusContent
{
	[self.view.window makeFirstResponder:self.previewing ? self.preview : self.textView];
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
	if (self.isViewLoaded && (!changed || self.note == changed)) {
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
	self.editButton.hidden = !self.previewing;
	self.infoTrailing.constant = self.previewing ? -85 : -20;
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
		if (self.previewing) {
			[self renderPreview];
		}
	}
	self.textView.editable = note && !note.isDeleted;
	self.textView.selectable = self.textView.editable;
	self.emptyLabel.hidden = note != nil;
	if (!note && self.store.notes.count == 0) {
		self.emptyLabel.stringValue = @"Create a note with ⌘N";
	}
	else {
		self.emptyLabel.stringValue = @"No Note Selected";
	}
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
	if (self.previewing) {
		[info addObject:@"Markdown Preview"];
	}
	NSURL* link = note.sharedLink;
	BOOL shared = note.isShared && !note.isDeleted;
	self.sharedLabel.stringValue = link ? @"Shared •" : @"Shared";
	self.sharedLabel.hidden = !shared;
	self.linkCopyButton.hidden = !link;
	self.linkHeight.constant = shared ? 36 : 0;
	if (![self.sharedLink.stringValue isEqual:link.absoluteString ?: @""]) {
		NSMutableParagraphStyle* style = [NSMutableParagraphStyle new];
		style.lineBreakMode = NSLineBreakByTruncatingMiddle;
		self.sharedLink.attributedStringValue = link ? [[NSAttributedString alloc] initWithString:link.absoluteString
			attributes:@{ NSLinkAttributeName: link, NSFontAttributeName: self.sharedLink.font, NSParagraphStyleAttributeName: style }] : [[NSAttributedString alloc] initWithString:@""];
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
	self.infoHeight.constant = info.count ? 34 : 0;
	self.infoLabel.hidden = info.count == 0;
}

- (void) copySharedLink:(id)sender
{
	[MBEditorController writeLinkForNote:self.note toPasteboard:NSPasteboard.generalPasteboard];
}

+ (void) writeLinkForNote:(MBNote *)note toPasteboard:(NSPasteboard *)pasteboard
{
	NSURL* url = note.sharedLink;
	if (url) {
		[pasteboard clearContents];
		[pasteboard setString:url.absoluteString forType:NSPasteboardTypeString];
	}
}

- (NSUndoManager *) undoManagerForTextView:(NSTextView *)textView
{
	return self.textUndoManager;
}

- (void) textDidChange:(NSNotification *)notification
{
	if (!self.updating) {
		[self.store editNote:self.note text:self.textView.string];
	}
}

@end

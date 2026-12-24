#import "MBEditorController.h"

@interface MBEditorController ()
@property (strong) MBNotesStore* store;
@property (strong) NSUndoManager* textUndoManager;
@property (strong) NSTextField* emptyLabel;
@property (strong) NSTextField* infoLabel;
@property (strong) NSLayoutConstraint* infoHeight;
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
	_textView.textContainerInset = NSMakeSize(23, 24);
	_textView.allowsUndo = YES;
	_textView.usesFindBar = YES;
	[_textView setupMarkdownWithFontSize:15];
	_textView.delegate = self;
	scroll.documentView = _textView;

	self.infoLabel = [NSTextField labelWithString:@""];
	self.infoLabel.font = [NSFont systemFontOfSize:12 weight:NSFontWeightMedium];
	self.infoLabel.lineBreakMode = NSLineBreakByTruncatingTail;
	self.infoLabel.translatesAutoresizingMaskIntoConstraints = NO;
	self.infoHeight = [self.infoLabel.heightAnchor constraintEqualToConstant:0];
	[self.view addSubview:self.infoLabel];

	self.emptyLabel = [NSTextField labelWithString:@"No Note Selected"];
	self.emptyLabel.font = [NSFont systemFontOfSize:18 weight:NSFontWeightMedium];
	self.emptyLabel.textColor = NSColor.secondaryLabelColor;
	self.emptyLabel.translatesAutoresizingMaskIntoConstraints = NO;
	[self.view addSubview:self.emptyLabel];
	[NSLayoutConstraint activateConstraints:@[
		[self.infoLabel.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:20],
		[self.infoLabel.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-20],
		[self.infoLabel.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor], self.infoHeight,
		[scroll.topAnchor constraintEqualToAnchor:self.infoLabel.bottomAnchor],
		[scroll.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
		[scroll.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
		[scroll.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
		[self.emptyLabel.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
		[self.emptyLabel.centerYAnchor constraintEqualToAnchor:self.view.centerYAnchor]
	]];
	[self displayNote:YES];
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
	[self updateWindowBackground];
	NSMutableArray* info = [NSMutableArray array];
	if (note.isShared) {
		[info addObject:@"Shared on Micro.blog"];
	}
	if (note.attachedBookTitle.length) {
		[info addObject:note.attachedBookTitle];
	}
	if (note.hasExternalEdit) {
		[info addObject:@"Edited locally"];
	}
	self.infoLabel.stringValue = [info componentsJoinedByString:@"  ·  "];
	self.infoHeight.constant = info.count ? 34 : 0;
	self.infoLabel.hidden = info.count == 0;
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

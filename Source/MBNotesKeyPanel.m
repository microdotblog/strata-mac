#import "MBNotesKeyPanel.h"
#import "MBNote.h"

@interface MBNotesKeyPanel ()
@property (strong) NSSecureTextField* field;
@property (strong) NSTextField* errorLabel;
@end

@implementation MBNotesKeyPanel

- (instancetype) initWithUsername:(NSString *)username
{
	self = [super initWithContentRect:NSMakeRect(0, 0, 372, 262)
		styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskFullSizeContentView backing:NSBackingStoreBuffered defer:NO];
	if (self) {
		self.title = [NSString stringWithFormat:@"Sync notes with @%@?", username];
		self.titleVisibility = NSWindowTitleHidden;
		self.titlebarAppearsTransparent = YES;
		self.releasedWhenClosed = NO;
		[self setupContent];
	}
	return self;
}

+ (NSSecureTextField *) secretKeyField
{
	NSSecureTextField* field = [[NSSecureTextField alloc] init];
	field.placeholderString = @"Secret key (mkey…)";
	[field setAccessibilityLabel:@"Micro.blog Notes secret key"];
	field.usesSingleLineMode = NO;
	field.cell.wraps = YES;
	field.lineBreakMode = NSLineBreakByCharWrapping;
	field.cell.scrollable = NO;
	return field;
}

+ (NSButton *) findKeyButton
{
	NSButton* find = [NSButton buttonWithTitle:@"Find My Key…" target:self action:@selector(openSettings:)];
	find.bordered = NO;
	find.contentTintColor = NSColor.linkColor;
	return find;
}

- (void) setupContent
{
	NSTextField* heading = [NSTextField wrappingLabelWithString:self.title];
	heading.font = [NSFont boldSystemFontOfSize:13];
	heading.lineBreakMode = NSLineBreakByCharWrapping;
	NSTextField* detail = [NSTextField wrappingLabelWithString:@"Enter your Micro.blog Notes secret key. Strata will upload notes created on this Mac to this account and keep a local copy. Your key stays in the Keychain."];
	heading.preferredMaxLayoutWidth = detail.preferredMaxLayoutWidth = 328;

	self.field = [MBNotesKeyPanel secretKeyField];
	[self.field setContentHuggingPriority:NSLayoutPriorityDefaultLow - 1 forOrientation:NSLayoutConstraintOrientationVertical];
	self.field.target = self;
	self.field.action = @selector(sync:);
	self.initialFirstResponder = self.field;

	self.errorLabel = [NSTextField wrappingLabelWithString:@"Enter the full key from Notes settings, including all 64 hexadecimal digits."];
	self.errorLabel.font = [NSFont systemFontOfSize:12];
	self.errorLabel.textColor = NSColor.systemRedColor;
	self.errorLabel.hidden = YES;
	NSStackView* input = [NSStackView stackViewWithViews:@[self.field, self.errorLabel]];
	input.orientation = NSUserInterfaceLayoutOrientationVertical;
	input.distribution = NSStackViewDistributionFill;
	input.alignment = NSLayoutAttributeLeading;
	input.spacing = 6;

	NSButton* find = [MBNotesKeyPanel findKeyButton];
	NSButton* cancel = [NSButton buttonWithTitle:@"Cancel" target:self action:@selector(cancelOperation:)];
	cancel.keyEquivalent = @"\e";
	NSButton* sync = [NSButton buttonWithTitle:@"Sync Notes" target:self action:@selector(sync:)];
	cancel.controlSize = sync.controlSize = NSControlSizeLarge;
	sync.keyEquivalent = @"\r";
	self.defaultButtonCell = sync.cell;
	NSStackView* buttons = [[NSStackView alloc] init];
	[buttons addView:find inGravity:NSStackViewGravityLeading];
	[buttons addView:cancel inGravity:NSStackViewGravityTrailing];
	[buttons addView:sync inGravity:NSStackViewGravityTrailing];
	NSView* content = self.contentView;
	for (NSView* view in @[heading, detail, input, buttons]) {
		view.translatesAutoresizingMaskIntoConstraints = NO;
		[content addSubview:view];
		[view.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:22].active = YES;
		[view.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-22].active = YES;
	}
	[NSLayoutConstraint activateConstraints:@[
		[heading.topAnchor constraintEqualToAnchor:content.topAnchor constant:20],
		[detail.topAnchor constraintEqualToAnchor:heading.bottomAnchor constant:10],
		[input.topAnchor constraintEqualToAnchor:detail.bottomAnchor constant:12],
		[input.heightAnchor constraintGreaterThanOrEqualToConstant:96],
		[self.field.widthAnchor constraintEqualToAnchor:input.widthAnchor],
		[self.errorLabel.widthAnchor constraintEqualToAnchor:input.widthAnchor],
		[buttons.topAnchor constraintEqualToAnchor:input.bottomAnchor constant:14],
		[buttons.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-16],
		[cancel.widthAnchor constraintGreaterThanOrEqualToConstant:80],
		[sync.widthAnchor constraintGreaterThanOrEqualToConstant:92]
	]];
}

+ (NSURL *) settingsURL
{
	return [NSURL URLWithString:@"https://micro.blog/account/notes/settings"];
}

+ (void) openSettings:(id)sender
{
	[NSWorkspace.sharedWorkspace openURL:self.settingsURL];
}

- (void) cancelOperation:(id)sender
{
	[self.sheetParent endSheet:self returnCode:NSModalResponseCancel];
}

- (void) sync:(id)sender
{
	_secretKey = [MBNote cleanKey:self.field.stringValue];
	if (!_secretKey) {
		self.errorLabel.hidden = NO;
		[self.field selectText:nil];
		return;
	}
	[self.sheetParent endSheet:self returnCode:NSModalResponseOK];
}

@end

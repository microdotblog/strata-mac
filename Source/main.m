#import <Cocoa/Cocoa.h>
#import "MBAppDelegate.h"

int main(int argc, const char* argv[])
{
	@autoreleasepool {
		NSApplication* app = [NSApplication sharedApplication];
		__attribute__((objc_precise_lifetime)) MBAppDelegate* delegate = [[MBAppDelegate alloc] init];
		app.delegate = delegate;
		[app run];
	}
	return 0;
}

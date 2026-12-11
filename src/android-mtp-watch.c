// android-mtp-watch — event-driven MTP automount trigger.
//
// This is the launchd job program for the *event* watcher. launchd starts it
// (via the LaunchEvents/com.apple.iokit.matching entry in the LaunchAgent
// plist) the moment a phone exposes its MTP interface, and also at login
// (RunAtLoad) so a phone that was already attached is caught.
//
// Why a compiled program and not the shell script: a launchd job that
// registers an IOKit launch event MUST consume that event stream with
// xpc_set_event_stream_handler(3), or launchd relaunches the job endlessly
// while the matching device stays attached (see xpc_events(3)). A shell
// script cannot call that API, so this tiny C shim does, then delegates the
// actual mounting to android-automount(1) in --supervise mode.
//
// The loop deliberately does NOT exit while the phone is present: exiting
// while a matching node still exists is exactly what causes the relaunch
// storm. It only returns once the device is gone, leaving launchd idle and
// nothing of ours running.
//
// Build:  clang -fblocks -O2 -o android-mtp-watch android-mtp-watch.c
// (blocks and libSystem are all that is needed; no frameworks, no Go.)
#include <xpc/xpc.h>
#include <dispatch/dispatch.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define AUTOMOUNT "/opt/homebrew/bin/android-automount"
#define LOGFILE   "/tmp/android-automount.log"

static dispatch_semaphore_t g_event;

static void logline(const char *msg) {
	FILE *f = fopen(LOGFILE, "a");
	if (!f)
		return;
	fprintf(f, "mtp-watch: %s\n", msg);
	fclose(f);
}

static int run(const char *cmd) {
	int rc = system(cmd);
	if (rc == -1)
		return -1;
	if (WIFEXITED(rc))
		return WEXITSTATUS(rc);
	return 128;
}

// True when a USB interface with class 6 (still image), subclass 1, protocol 1
// (MTP) is present -- the same condition the poll watcher checks and the same
// one the LaunchEvents match fires on.
static int mtp_present(void) {
	return run("ioreg -r -c IOUSBHostInterface -l 2>/dev/null | "
		   "awk '/\"bInterfaceClass\" = 6/{c=1}"
		   "/\"bInterfaceSubClass\" = 1/{s=1}"
		   "/\"bInterfaceProtocol\" = 1/{p=1}"
		   "END{exit !(c&&s&&p)}'") == 0;
}

int main(void) {
	g_event = dispatch_semaphore_create(0);
	dispatch_queue_t q =
		dispatch_queue_create("com.pinchiyadav.android-mtp-watch", NULL);

	xpc_set_event_stream_handler("com.apple.iokit.matching", q,
	    ^(xpc_object_t event) {
		const char *name = xpc_dictionary_get_string(
		    event, XPC_EVENT_KEY_NAME);
		logline(name ? name : "event");
		dispatch_semaphore_signal(g_event);
	});

	// RunAtLoad lands here with no pending event: give a real attach event a
	// moment to arrive, then fall through regardless so an already-attached
	// phone is still handled.
	dispatch_semaphore_wait(g_event,
	    dispatch_time(DISPATCH_TIME_NOW, 1ull * NSEC_PER_SEC));

	for (;;) {
		// --supervise blocks while the phone is mounted and returns once
		// the volume is down (unplugged, ejected, or the mount failed).
		run(AUTOMOUNT " --supervise");
		if (!mtp_present())
			break; // phone gone -> exit, launchd goes idle
		// Still attached but not mounted: wait for the next event (the
		// charge -> File-transfer re-enumeration) rather than spin.
		dispatch_semaphore_wait(g_event,
		    dispatch_time(DISPATCH_TIME_NOW, 30ull * NSEC_PER_SEC));
	}

	logline("device gone; watcher exiting");
	return 0;
}

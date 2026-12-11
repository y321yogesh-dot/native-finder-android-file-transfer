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
// Build:  clang -fblocks -Wall -O2 -framework IOKit -framework CoreFoundation \
//             -o android-mtp-watch android-mtp-watch.c
// (blocks, IOKit and CoreFoundation are all that is needed; no Go.)
// install.sh passes -DAUTOMOUNT=... and -DLOGFILE=... for the install prefix
// and log path.
#include <xpc/xpc.h>
#include <dispatch/dispatch.h>
#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#ifndef AUTOMOUNT
#define AUTOMOUNT "/opt/homebrew/bin/android-automount"
#endif

static dispatch_semaphore_t g_event;

// The log path: install.sh bakes it with -DLOGFILE, but a build without it
// (e.g. the shipped prebuilt) derives it from $HOME so it still lands in the
// same place the shell scripts use.
static const char *log_path(void) {
#ifdef LOGFILE
	return LOGFILE;
#else
	static char buf[1024];
	static int done = 0;
	if (!done) {
		const char *home = getenv("HOME");
		if (home)
			snprintf(buf, sizeof buf,
			    "%s/Library/Logs/android/android-automount.log", home);
		else
			snprintf(buf, sizeof buf, "/tmp/android-automount.log");
		done = 1;
	}
	return buf;
#endif
}

// Create every directory component of path (best effort; mkdir ignores EEXIST
// via the return value we discard).
static void make_parents(const char *path) {
	char tmp[1024];
	snprintf(tmp, sizeof tmp, "%s", path);
	for (char *p = tmp + 1; *p; p++) {
		if (*p == '/') {
			*p = '\0';
			mkdir(tmp, 0755);
			*p = '/';
		}
	}
}

static void logline(const char *msg) {
	const char *path = log_path();
	make_parents(path);
	// Appends directly. Size-based rotation lives in scripts/lib.sh log(),
	// which the shell watcher calls; event lines here are rare, so the file
	// is rotated on the next shell-side write.
	FILE *f = fopen(path, "a");
	if (!f)
		return;
	time_t now = time(NULL);
	struct tm tmv;
	localtime_r(&now, &tmv);
	char ts[32];
	strftime(ts, sizeof ts, "%Y-%m-%d %H:%M:%S", &tmv);
	fprintf(f, "%s  mtp-watch: %s\n", ts, msg);
	fclose(f);
}

// Run a program without a shell: fork/exec with an explicit argv, then wait.
// This removes the shell (and its PATH lookup, quoting and signal handling)
// from the picture.
static int run(const char *path, char *const argv[]) {
	pid_t pid = fork();
	if (pid < 0)
		return -1;
	if (pid == 0) {
		execv(path, argv);
		_exit(127);
	}
	int status = 0;
	if (waitpid(pid, &status, 0) < 0)
		return -1;
	if (WIFEXITED(status))
		return WEXITSTATUS(status);
	return 128;
}

static int run_automount(void) {
	char *const argv[] = {(char *)AUTOMOUNT, "--supervise", NULL};
	return run(AUTOMOUNT, argv);
}

// Read an integer property from an IOKit service, or -1 if absent/not numeric.
static int int_prop(io_service_t svc, CFStringRef key) {
	CFTypeRef v =
	    IORegistryEntryCreateCFProperty(svc, key, kCFAllocatorDefault, 0);
	if (!v)
		return -1;
	int r = -1;
	if (CFGetTypeID(v) == CFNumberGetTypeID()) {
		int64_t n = 0;
		if (CFNumberGetValue((CFNumberRef)v, kCFNumberSInt64Type, &n))
			r = (int)n;
	}
	CFRelease(v);
	return r;
}

// True when a USB interface with class 6 (still image), subclass 1, protocol 1
// (MTP) is attached -- the same condition the poll watcher checks and the same
// one the LaunchEvents match fires on. Queries IOKit directly, so the three
// attributes are always read from the same interface node: no text parsing,
// no cross-interface false positives, and no shell.
static int mtp_present(void) {
	CFMutableDictionaryRef match = IOServiceMatching("IOUSBHostInterface");
	if (!match)
		return 0;
	io_iterator_t it = 0;
	if (IOServiceGetMatchingServices(kIOMainPortDefault, match, &it) !=
	    KERN_SUCCESS)
		return 0;

	int found = 0;
	io_service_t svc;
	while (!found && (svc = IOIteratorNext(it))) {
		if (int_prop(svc, CFSTR("bInterfaceClass")) == 6 &&
		    int_prop(svc, CFSTR("bInterfaceSubClass")) == 1 &&
		    int_prop(svc, CFSTR("bInterfaceProtocol")) == 1)
			found = 1;
		IOObjectRelease(svc);
	}
	IOObjectRelease(it);
	return found;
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
		run_automount();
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

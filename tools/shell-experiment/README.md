# PXDE unified shell experiment

This is a source-tree test, not a new PXDE release. It leaves the normal
session and CPAN files alone. It opens a desktop, panel, and test launcher
in one Perl process, using one Linux::Event loop and one RmlUi runtime.
Each surface still has its own native window and renderer.

## Try it

From the perl-PXDE checkout:

    perl tools/shell-experiment/shell.pl --check
    perl tools/shell-experiment/shell.pl

Preview mode uses normal windows, so it can run in XFCE. It needs
Linux::Event 0.122 and RmlUi 0.06 or newer. Press Quit or Ctrl+C to stop.
Click Applications to show or hide the test launcher. Closing a window
with the window manager ends the test. The test prints frame counts on exit.

For real desktop and dock window types, use a private Xephyr display
with XFWM4 and no other desktop or panel. This mode also needs
PXDE::Desktop::X11 from the shared-themes branch and PXDE::Panel::X11
from the panel-launcher branch on your Perl library path.

    sh tools/shell-experiment/nested.sh 101 1280x800

The helper starts a private Xephyr display, XFWM4 and a test xterm.
It uses software OpenGL and temporary home and config folders. It does
not start the normal PXDE service or panel. Move the xterm over the
desktop, maximize it to test the dock's reserved space, and open and
hide the test launcher from the panel. Quit closes the test display.
This is isolation for testing, not a security sandbox.

If the desktop module is not installed yet, set PERL5LIB to the absolute
source lib folders of PXDE::Desktop and PXDE::Panel. Both must use their
current development branches. The helper checks that these modules load.

Do not use desktop mode on your normal XFCE display. Screen size changes
and multiple monitors are not supported in this first test.

## Make it yours

Copy the theme outside the checkout:

    cp -r tools/shell-experiment/themes/default /tmp/pxde-my-theme
    perl tools/shell-experiment/shell.pl --theme /tmp/pxde-my-theme --check
    perl tools/shell-experiment/shell.pl --theme /tmp/pxde-my-theme

Change common.rcss for colors, fonts and button sizes. Change the RML
files to move or remove controls. Change shell.json to add or remove
surfaces, change size or position, or move the dock from bottom to top.
In desktop mode the desktop fills the root screen and a dock spans its
edge; the preview uses the given pixel sizes and positions. Use 0 or 1
for visible and reserve. Reserve space applies only to a real dock.
A surface name must be unique; a document is a local .rml filename.

Clock and date widgets can be placed anywhere in your RML. A button with the ID
toggle-NAME shows or hides the surface with that name. A button with the
ID quit-shell stops the test. The theme cannot run Perl through these
bindings.

## Clock and date widgets

Add these elements to any surface's RML body:

    <div id="pxde-clock">--:--:--</div>
    <span id="pxde-clock-short" data-format="%H:%M">--:--</span>
    <div id="pxde-date" data-format="%A, %B %d">Date</div>

Use pxde-clock or pxde-date as the ID, or add a suffix starting with
a dash. Each ID must be unique in its document. The old clock ID still
works. Style the elements with RCSS as you would any other element.
Widgets replace their own text, so do not put other controls inside them.

The optional data-format controls the displayed time or date. Use
%H for 24-hour time, %I for 12-hour time, %M for minutes, %S for seconds,
%p for AM or PM, %Y for year, %m for month number, %d for day,
%a or %A for weekday, %b or %B for month name, and %% for a percent sign.

All windows share one time sample each second. A widget updates only
when its displayed text changes. A date-only surface does not need to
redraw every second just for its date. Other events can still cause
redraws. Live reload binds the new widgets automatically.

## System monitor widgets

Add these to any RML body:

    <div>CPU: <span id="pxde-cpu"></span></div>
    <div>Memory: <span id="pxde-memory"></span></div>
    <div>CPU: <span id="pxde-cpu-detail" data-precision="1"></span></div>

Each widget shows a percentage. Add a unique suffix to the ID for
more copies in the same document. Use data-precision="0", "1" or "2"
to choose the number of decimal places. The default is zero.

CPU is the busy percentage across all CPUs, based on /proc/stat.
Idle and I/O wait count as idle. The first sample needs a second
reading, so it shows -- until then. Memory is total minus available
memory, as a percentage of total memory from /proc/meminfo.
These are system metrics, not metrics for the shell process.

The shell reads each requested metric once per second, even when
several windows use it. If no loaded widget needs a metric, that
file is not read. A hidden window can still request a metric.
Missing data shows --. Only changed display values mark a surface
dirty.

The default common.rcss now gives div elements block layout.
Use span for inline text, or the vertical and horizontal classes
for flex layouts. Existing personal theme copies are not changed
by updates to the bundled theme.

## Graphical meters

A CPU or memory widget can also control the size of an element instead
of showing text. Put the widget inside a fixed-size track:

    <div>CPU: <span id="pxde-cpu"></span></div>
    <div class="meter">
        <div class="meter-fill" id="pxde-cpu-bar"
             data-display="bar"></div>
    </div>

For a vertical meter that fills from the bottom:

    <div class="meter-vertical">
        <div class="meter-fill-vertical" id="pxde-memory-bar"
             data-display="vertical-bar"></div>
    </div>

The bar mode sets the fill width; vertical-bar sets its height.
The same CPU and memory data feed text and meter widgets. Each meter
changes only when its rounded percentage changes. Use data-precision
to control rounding. A missing reading gives an empty fill and sets
data-available="0" on the fill. A valid reading sets it to "1".

The bundled stylesheet provides the four meter classes. Copy those
rules into an existing personal theme if needed. Change track size,
fill color, borders and positioning in RCSS. A vertical track needs
a fixed height, with the fill positioned at its bottom. The widget
owns only its changing width or height, not the surrounding layout.
Keep labels outside the fill element.

## Edit a running theme

Leave the shell running and open your theme folder in an editor. Save
changes to a top-level RML or RCSS file. The shell uses Linux::Event's
inotify watcher to reload the documents after a short delay. It does
not create new native windows or restart its event loop. The launcher
stays hidden if it was hidden before the edit. The clock and buttons
are connected again in the new documents.

Use local stylesheets with this form in the RML head:

    <link type="text/rcss" href="common.rcss"/>

The shell reads the stylesheet fresh on each reload. If a file is
missing, incomplete, or fails to load, the old documents are kept.
RmlUi can recover from some markup and style errors, so not every
invalid edit can be detected. Check the terminal for messages.

You can also edit shell.json while the shell is running. In preview
mode, change width, height, x or y to resize or move a window. In real
desktop mode, change a dock's height, edge or reserve setting. The dock
still spans the screen edge, and the desktop still fills the screen.
Popup windows can also be resized and moved. XFWM4 may adjust or reject
window geometry requests. Invalid layout changes are rejected before
applying them; if a native request throws an error, the shell attempts
to restore the old geometry.

You can add or remove surfaces in shell.json while the shell runs.
Give each new surface a unique name and a local RML document. The shell
loads new windows before closing any old ones. Existing windows keep
their documents and visibility. Keep at least one visible surface.

Save additions and removals separately from changes to existing window
geometry. Changing the type, document, or initial visibility of an
existing surface still needs a restart. A new name counts as a new
surface. In real desktop mode, remove a desktop before adding another
desktop with a different name, keeping another visible surface.

If a new window fails to load, the shell tries to close only the new
windows and keep the previous layout. A failure while destroying old
native windows cannot be rolled back safely; the shell exits in that
case. Buttons pointing to removed surfaces do nothing until the target
exists again.

Image and SVG asset changes are not watched yet. Use --no-watch to turn
off live reload, for example in a controlled performance test.

## Measure it

For a 30-second run:

    perl tools/shell-experiment/shell.pl --seconds 30

Or measure in the private display:

    sh tools/shell-experiment/nested.sh 101 1280x800 --seconds 30

The shell reports its CPU time, CPU use as a percentage of one core,
RSS, PSS, private memory and frame counts. The memory sample is taken
just before shutdown. CPU time covers the main loop, not startup or
cleanup. These numbers exclude Xephyr, XFWM4 and other processes.
The event pump count is not the same as CPU wakeups. The report also
shows how many SDL events were processed and how often the event fd
callback ran.

Try a longer fallback interval in another idle run:

    sh tools/shell-experiment/nested.sh 101 1280x800 --seconds 30 --poll-ms 50

The default fallback remains 20 ms. A longer interval may delay input
that does not wake the SDL event fd. Use the printed frame counts to
check that the hidden launcher does not render. Compare equivalent
visible surfaces, same resolution, graphics driver, theme, and duration.

This first test uses a bounded SDL event pump and draws visible surfaces
on input or clock changes. Input may mark all visible surfaces for redraw.
It does not yet schedule RCSS animations.
The launcher is a placeholder; task lists, app launching, and session
actions are not connected yet. This is a test of the layout and runtime,
not a fair performance comparison with a fully working PXDE session.

## Diagnose extra redraws

If the idle frame rate is unexpectedly high, compare two timed runs
with the same display size and polling interval:

    sh tools/shell-experiment/nested.sh 101 1280x800 --seconds 30
    sh tools/shell-experiment/nested.sh 101 1280x800 --seconds 30 --clock-only

Do not interact with either run. The diagnostic still pumps SDL events
but skips redraws caused only by those events. Clock and explicit
changes still draw. Input, exposure and hover changes may not be drawn
promptly in this mode; do not use it as a normal desktop. The report
separates dirty frames from event-only frames and counts surface toggles.
CPU and frame differences help isolate unnecessary rendering without
changing the normal shell behavior.


## External provider experiment

A scheduled provider is a normal program that prints one JSON object to stdout
and exits successfully. A persistent provider prints one JSON object per line
and stays running. It may use blocking I/O. It does not run inside
the shell process.

    perl tools/shell-experiment/provider-probe.pl
    perl tools/shell-experiment/provider-probe.pl --timeout 2
    prove -v tools/shell-experiment/providers.t

The manager test needs Linux::Event 0.122. It skips when that module is
not installed. The manager can also be enabled in the graphical shell as described below.

The manager starts trusted commands using argument arrays, not shell
command strings. It samples each provider once per interval, measured
from the end of its last run. Runs of one provider never overlap.
It accepts at most 64 KiB of JSON per run and only publishes data
after a successful exit. Failed updates keep the last good data.
A revision number changes only when the JSON data changes.

The caller drives tick() from its existing loop and calls stop()
on shutdown, then continues driving the loop until busy() is false.
Timeouts use pidfd SIGKILL on the direct child. This is not a sandbox
and does not contain subprocesses or enforce CPU or memory limits.
The manager currently supports at most 16 providers in total.
It does not yet support removal or automatic
execution from theme files. Visual themes must not authorize code.


### Display external data in the shell

From the repository root, add the following inside the body of an RML
document in your personal theme:

    <div>Temperature: <span id="pxde-value-temp"
         data-source="weather.temperature"></span></div>
    <div>Conditions: <span id="pxde-value-conditions"
         data-source="weather.conditions"></span></div>

Start the shell with a trusted provider configuration:

    perl tools/shell-experiment/shell.pl --theme "$HOME/pxde-live-theme" \
        --providers tools/shell-experiment/providers/example.json

The example provider sleeps for five seconds and then prints mock weather
data. The interface displays -- until it receives data. It then displays
72 and Sunny. The provider repeats 15 seconds after each completed run.
Try opening the launcher, moving windows, or editing the theme while
the provider is sleeping.

The provider file is a JSON array of named commands, with an interval
and timeout in seconds. Review it before passing it to --providers.
Relative command paths are relative to the shell's working directory,
not to the theme or provider configuration file. The example assumes
you start in the repository root. A theme cannot start a provider.
The --check option still checks the theme only.

The shell checks provider revisions on each loop turn and decodes a
result only when its revision changes. Several updates received in one
turn are combined into the latest snapshot. Clocks and system metrics
are still sampled once per second. All surfaces can read the same
result. A value element accepts only a top-level scalar field (or JSON
boolean); missing, structured or oversized values display --. Data
is escaped before being displayed as text, never interpreted as markup.
A failed provider run leaves the previous data in place. The provider
configuration is read at startup, not reloaded with the theme.

This ID/data-source convention is a temporary adapter, not a permanent
widget API. Richer bindings, demand-based
start/stop, stale-data indicators and subprocess containment are not
implemented in this experiment.


### Persistent providers

A persistent provider stays alive and writes one complete JSON object
per line to stdout. Flush each line so it reaches the shell promptly.
For example:

    use v5.36;
    use JSON::PP qw(encode_json);
    $| = 1;
    my $count = 0;
    while (1) {
        say encode_json({ count => ++$count, pid => $$ });
        sleep 1;
    }

Each object replaces the whole previous snapshot. It does not merge
fields. Output is data only, not executable markup. Incomplete lines
are buffered until a newline arrives, and complete lines are published
while the child is still alive. Duplicate data does not change its
revision. The shell reads the latest snapshot after the loop receives data.

Select the persistent mode in the trusted provider configuration:

    {
        "name": "counter",
        "mode": "persistent",
        "command": ["perl", "tools/shell-experiment/providers/counter.pl"],
        "restart_delay": 5
    }

This object goes inside the provider configuration array. The default
mode remains scheduled. Persistent providers do not use interval.
They restart after exiting, even after a clean exit. The default restart
delay is five seconds (minimum one second). They have no timeout by
default, because an event-driven provider may be silent for hours.
An optional timeout limits the wait for the first complete valid line
and for subsequent complete valid lines.

A line may contain up to 64 KiB before its newline. The manager limits
a stream to 100 complete lines per one-second counting window. Invalid
JSON, an oversized line, or excess lines stop that child and trigger
a delayed restart. An incomplete final line is rejected. Last good data
is kept. These limits are not a CPU or memory sandbox. The shell still
does not supervise subprocess trees.

Add this inside an RML body:

    <div>Count: <span id="pxde-value-counter"
         data-source="counter.count"></span></div>
    <div>PID: <span id="pxde-value-pid"
         data-source="counter.pid"></span></div>

From the repository root:

    prove -v tools/shell-experiment/providers.t
    perl tools/shell-experiment/shell.pl --theme "$HOME/pxde-live-theme" \
        --providers tools/shell-experiment/providers/persistent.json

The example runs both the counter and scheduled mock weather provider.
The count rises while the child PID stays the same. Quit the shell to
stop its direct children. To test restart, terminate the displayed
counter PID from another terminal and watch the count start over with
a different PID. Providers can optionally accept the named actions described below.


### Interactive providers

A persistent provider may also read JSON lines from stdin. This can
be an ordinary blocking read; only the child waits, not the desktop.

Add an actions array to the trusted provider configuration to enable
stdin and name the allowed actions. For example:

    {
        "name": "control",
        "mode": "persistent",
        "command": ["perl", "tools/shell-experiment/providers/control.pl"],
        "actions": ["increment", "decrement", "reset"]
    }

Add a button with the ID pxde-action-PROVIDER-ACTION for each desired
action. For now each action has one such ID per document.

    <div>Count: <span id="pxde-value-control"
         data-source="control.count"></span></div>
    <button id="pxde-action-control-increment">+</button>
    <button id="pxde-action-control-decrement">-</button>
    <button id="pxde-action-control-reset">Reset</button>

Start from the repository root:

    prove -v tools/shell-experiment/providers.t
    perl tools/shell-experiment/shell.pl --theme "$HOME/pxde-live-theme" \
        --providers tools/shell-experiment/providers/interactive.json

Clicking the increment button sends this JSON line to control.pl:

    {"action":"increment"}

The provider changes its state and prints its new full JSON object
to stdout as usual. The shell displays the latest data on its next loop turn. The example also runs the previous clock-like
counter and scheduled weather provider.

Only explicitly configured actions can be sent. Theme markup cannot
supply an executable, new action name or arguments. An action is not
replayed when a provider restarts. The shell queues at most 64 clicks
per pump, and the manager accepts at most 20 actions per provider per
one-second counting window, with at most 4096 pending userspace input
bytes. The kernel pipe can hold additional bytes. An accepted write
is not proof that the provider performed the action. Rejected actions
are dropped; there is no reply/acknowledgment protocol yet.

The ID convention is experimental. This is not a security sandbox;
review the trusted commands and the effects of each allowed action.
Do not put dangerous actions in a theme-accessible allowlist.

# PXDE unified shell — architecture draft

Status: proposed design, not a public API.

## Why we changed direction

PXDE began with separate graphical programs for the desktop, panel and
launcher. The unified-shell experiment showed that one graphical process
can manage several native X11 windows while keeping each surface
independent. A single event loop can handle input, data and rendering.

The goal is a small, responsive Linux desktop that is easy to change.
We do not want to maintain a large catalog of special-purpose widgets.

## What has been tested

The experiment at e6ed21f demonstrates:

- Separate desktop, dock and popup surfaces in one RmlUi runtime.
- Live edits to RML and RCSS, and supported layout and surface changes.
- Scheduled external programs returning JSON.
- Persistent external programs streaming JSON objects.
- Named actions sent back to persistent programs.
- Shared data across graphical surfaces.
- Provider failure, output limits, restart and direct child cleanup.
- Provider-driven display updates without waiting for a clock tick.
  The developer confirmed an improvement in interactive button latency.

This is a working proof of concept, not a complete desktop session.
Keep the experiment available as a reference. Do not release it to CPAN.

## Proposed structure

PXDE::Shell owns graphical surfaces and user interaction. Each surface
has its own native window and RmlUi context where required. A panel is
a role of a surface, not necessarily another application process.

Linux::Event drives the shell. RmlUi handles graphical layout, input and
rendering. Both remain general-purpose libraries.

External providers supply data and perform actions. They do not need
a PXDE library or an event loop. They may be written in any language.
Blocking code stays outside the graphical process.

PXDE::Service can continue to supply shared desktop information such
as the application catalog, icons and X11 state. Do not duplicate that
work for every widget. Keep XFWM4 as the window manager for now.

Keep the existing desktop, panel, launcher and session distributions
working while we decide how to reuse their useful code. Do not remove
or merge their public APIs as part of this design.

## Customization

A user should be able to change a surface using ordinary RML, RCSS
and assets. The layout describes which surfaces exist, their roles,
positions and documents.

A widget should be reusable in more than one surface or theme.
Its appearance should not require changes to its data provider.
A clock, a task list and a custom weather display should use the same
general data and action mechanism where practical.

A simple display should not require a package manifest or any code.
An advanced widget may use a separate provider. A provider may serve
many widgets or surfaces, and should not be duplicated just because
its data appears in more than one place.

The visual theme is not permission to execute a program. Executable
commands and allowed actions are enabled through separate trusted
configuration. Review the behavior of providers before enabling them.

## Proposed provider contract

Keep the tested simple protocol as the starting point:

- Scheduled mode: one JSON object on stdout, then a successful exit.
- Persistent mode: one complete JSON object per line on stdout.
- Interactive mode: a persistent provider may receive named JSON
  actions on stdin when the user has explicitly enabled them.
- Data is shared as a snapshot. An update replaces the previous
  snapshot, not individual fields.
- Failed updates keep the last good data. Report stale or unavailable
  state separately from the provider's own data.
- Do not replay actions automatically after a restart.

The wire protocol, action arguments, result acknowledgments and
versioning are not final. Keep the first public contract small.

The current manager runs in the shell and uses asynchronous pipes.
A separate supervisor process is an option if measurements or failure
testing show that it is useful. Do not require another daemon without
a reason. Process isolation is not a security sandbox.

## Data binding

The current pxde-value and pxde-action ID conventions are temporary.
Do not expand them into a new general-purpose markup language.

Investigate native RmlUi data models as the next foundation. They
should be useful to any Perl RmlUi application, not just PXDE.

Start with a minimal scalar model, then prove nested objects and
arrays, named actions, context lifetime, and multi-window behavior.
PXDE should be able to publish a provider snapshot to each interested
context without executing provider code in that context.

Compare the resulting RML with the experiment before choosing a
permanent interface.

## Unfinished work

- Portable widget composition and a simple way to share widgets.
- Demand-based provider start and stop, with shared subscriptions.
- Stale data and failure indicators.
- Process-tree cleanup, resource limits and stronger flood protection.
- Provider diagnostics and safe action arguments.
- Event-driven repaint and animation scheduling, with idle benchmarks.
- Real taskbar, application launch and session integration.
- Native data binding and context lifetime tests.
- A migration plan for the existing PXDE distributions.

## Development order

1. Preserve the working prototype.
2. Prove a small general-purpose RmlUi data model API in its own
   development branch.
3. Connect that API to an experimental provider snapshot. Test data
   and actions in more than one context.
4. Design reusable widget composition from the results.
5. Decide distribution boundaries and build the first production shell.
6. Compare with the existing desktop using equivalent workloads in
   XFCE4 and Xephyr. Verify responsiveness, idle CPU, memory and cleanup
   before replacing the existing session components.

Keep Linux as the target for PXDE, Perl 5.36 as the minimum, and
documentation easy to read. Prefer measured results to assumptions.

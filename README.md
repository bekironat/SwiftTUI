# SwiftTUI & SwiftGrip

**SwiftTUI** is a cross-platform Terminal User Interface (TUI) framework for Swift 6 inspired by **[Ratatui](https://ratatui.rs)** with a declarative **SwiftUI** API.

Included in this repository are two comprehensive sample projects:
1. **`SwiftGrip`**: An IntelliJ DataGrip-inspired terminal SQLite IDE built on `SwiftTUI` featuring a hierarchical Database Schema Explorer, multi-line SQL Console with syntax highlighting and **cursor-anchored SQL Autocomplete**, `EXPLAIN QUERY PLAN` inspector, visual analytics (`BarChart` + sub-pixel Braille `Canvas`), and an interactive 2D Data Grid with inline cell editing and staged transactions.
2. **`SwiftTUIGallery`**: An interactive 7-category component showcase previewing every implemented view, container, chart, navigation stack, transition container, and input control in the framework.

![SwiftGrip Terminal SQLite IDE](Screenshots/swiftgrip_main.png)

*SwiftGrip running in a 120×36 terminal window with 3-pane layout, syntax-highlighted SQL editor, live data grid, and execution latency sparkline.*

<p align="center">
  <img src="Screenshots/swiftgrip_autocomplete.png" width="48%" alt="Cursor-Anchored Autocomplete" />
  <img src="Screenshots/swiftgrip_analytics.png" width="48%" alt="Visual Analytics & Telemetry" />
</p>
<p align="center">
  <img src="Screenshots/swiftgrip_staged_transaction.png" width="48%" alt="Staged Transaction & Cell Editing" />
  <img src="Screenshots/swiftgrip_help_diagnostics.png" width="48%" alt="Help Modal NavigationStack Diagnostics" />
</p>

---

## Component Showcase (`SwiftTUIGallery`)

<p align="center">
  <img src="Screenshots/gallery_typography.png" width="48%" alt="Typography & Borders" />
  <img src="Screenshots/gallery_layout.png" width="48%" alt="Layout & Containers" />
</p>
<p align="center">
  <img src="Screenshots/gallery_inputs.png" width="48%" alt="Inputs & Autocomplete" />
  <img src="Screenshots/gallery_tree_and_table.png" width="48%" alt="Tree & Table" />
</p>
<p align="center">
  <img src="Screenshots/gallery_charts.png" width="48%" alt="Charts & Gauges" />
  <img src="Screenshots/gallery_modal_sheet.png" width="48%" alt="Modal Sheets & Overlays" />
</p>
<p align="center">
  <img src="Screenshots/gallery_navigation.png" width="48%" alt="Navigation & Animations" />
  <img src="Screenshots/gallery_navigation_pushed.png" width="48%" alt="Pushed NavigationStack & Spring Transition" />
</p>

---

## Comparison with Other TUI Frameworks

| Feature / Dimension | **SwiftTUI (This Project)** | **Ratatui** | **BubbleTea** | **Textual** | **Ink** |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **Primary Language** | **Swift 6** | Rust | Go | Python | TypeScript / Node.js |
| **UI Paradigm** | **Declarative SwiftUI DSL** (`@ViewBuilder`, `@State`, `@Binding`, `@Observable`) | Immediate mode render closure (`terminal.draw(...)`) | Elm Architecture (`Init`, `Update`, `View`) | Widget Tree + Async DOM events + CSS | React reconciler for terminal CLI |
| **Double-Buffered Diffing** | **Yes** (SGR Delta encoding + `CSI ? 2026 h/l`) | **Yes** (industry gold standard) | Text buffer string diffing | Render tree invalidation | ANSI escape string patches |
| **Layout System** | **Two-Pass Proposed Size Negotiation** (`VStack`, `HStack`, `ZStack`, `HSplitView`) | Cassowary constraint solver / Flex (`Layout::default()`) | LipGloss box model (manual coordinate calculation) | CSS Grid / Flexbox | Yoga Flexbox |
| **State Reconciliation** | **Automatic Tree Reconciliation** with stable widget state paths | Manual user struct state ownership | Explicit TEA messages (`tea.Msg`, `tea.Cmd`) | Reactive attributes & DOM signals | React virtual DOM hooks |
| **Unicode & Wide Characters** | **UAX #11 full width**, Emoji, combining marks, continuation tracking | **Yes** (via `unicode-width`) | **Yes** (via `muesli/reflow`) | **Yes** (Rich engine) | Node string width approximations |
| **Floating Overlays & Popups** | **Deferred Z-Index Layer** (cursor-anchored autocomplete, `.sheet`) | `Clear` widget + manual rect slicing | Manual overlay stitching | DOM floating layers / modals | React portal simulation |
| **2D Table & Inline Editing** | **Built-in virtualized 2D grid** with sorting, PK tracking, staged edits | `Table` widget (read-only; edits require custom input tracking) | `bubbles/table` (read-only row selection) | `DataTable` widget with full events | Third-party table components |
| **External Dependencies** | **Zero** (Pure Swift Standard Library + Darwin/Glibc + SQLite C API) | Minimal (Crossterm backend) | Minimal (Termenv, Lipgloss) | Heavy (Rich, AsyncIO, PyPI deps) | Heavy (Node runtime, React, Yoga) |

---

## Features

- **Zero External Dependencies**: Pure Swift 6 using only the Swift Standard Library, `Observation`, `Foundation`, `Darwin`/`Glibc` (`termios`/`ioctl`), and system `sqlite3`.
- **Ratatui-Grade Cell Buffer & Diff Renderer**:
  - Double-buffered 2D [`Buffer`](Sources/SwiftTUI/Rendering/Buffer.swift) with East Asian Wide / Emoji grapheme width calculation ([`UnicodeWidth`](Sources/SwiftTUI/Core/UnicodeWidth.swift)) and automatic orphaned half-cell cleanup.
  - Minimal ANSI/VT escape diffing ([`DiffRenderer`](Sources/SwiftTUI/Rendering/DiffRenderer.swift)) wrapped in synchronized output (`CSI ? 2026 h` / `l`).
  - Deferred top-level overlay z-layer so cursor-anchored popovers (`AutocompletePopup`) and modals (`.sheet`) float cleanly over split panes without clipping.
- **Declarative SwiftUI Subset, Navigation & Animation Engine**:
  - `App`, `Scene`, `WindowGroup`, `View`, and variadic parameter-pack `@ViewBuilder`.
  - Retained state reconciliation supporting `@State`, `@Binding`, `@Observable`, `@FocusState`, and `@Environment`.
  - **Hierarchical Navigation**: `NavigationStack`, `NavigationLink`, `navigationTitle`, `NavigationSplitView` (2- and 3-column), interactive breadcrumb path headers (`Dashboard > Details`), automatic `[< Back (Esc)]` pop affordances, mouse clicking, and `DismissAction` (`@Environment(\.dismiss)`).
  - **Modal Sheets, Alerts, Dialogs, Menus & Toasts**: `.sheet(isPresented:)`, `.alert(_:isPresented:message:buttons:)`, `.confirmationDialog(_:isPresented:buttons:)`, right-click / `Ctrl+E` `.contextMenu(items:)`, and top-right `.toast(isPresented:style:message:)` banners rendered via deferred top-level z-layers.
  - **View Lifecycle & Structured Concurrency**: `.onAppear`, `.onDisappear`, `.onChange(of:)`, and `.task(id:priority:_:)` with automatic `Task` cancellation when views unmount.
  - **Full Declarative Animation & Transitions**: timing curves (`.linear`, `.easeIn`, `.easeOut`, `.easeInOut`), damped harmonic spring physics (`.spring`, `.bouncy`), `VectorArithmetic`, TrueColor 24-bit RGB lerp, `withAnimation`, `AnimatableValue`, `TimelineView` (30fps/60fps periodic scheduling), and `TransitionContainer` (`.transition(.slide)`, `.opacity`, `.move(edge:)`).
  - Two-pass layout negotiation (`ProposedViewSize` -> `Size`) with `VStack`, `HStack`, `ZStack`, `Grid` / `GridRow`, `LazyVGrid` (`GridItem`), `Spacer`, `Divider`, `ScrollView`, `GeometryReader`, and mouse-draggable `HSplitView` / `VSplitView`.
- **Rich Terminal Widgets, Visualizations & Autocomplete**:
  - `TextField` and multi-line `TextEditor` (line numbers, syntax highlighting hook, cursor-anchored `AutocompletePopup`).
  - **Form Controls & Pickers**: `Picker` (`.segmented` inline and `.menu` floating dropdown), `Stepper`, `Slider`, `Button`, `Toggle`, and `TabBar`.
  - **Rich Text, Syntax Highlighting & AI Agent Widgets**: Zero-dependency `Markdown` view (word-wrapping, GFM tables, OSC-8 links, and built-in 11-language `SyntaxHighlighter` for fenced code blocks), `DiffView` (unified & side-by-side with intra-line word diffing), `StreamingMarkdown` (auto-follow token streams), `ToolCallCard`, `ApprovalPrompt`, and `ChatComposer`.
  - **Embedded Terminal & DevTools**: `TerminalView` with native POSIX PTY (`openpty` + `TIOCSWINSZ`) and `VT100Emulator` screen grid, `LogView` (ANSI SGR parser + auto-tail), `CommandPalette`, `VirtualizedList`, `FilePicker`, `DatePicker`, `Digits`, `FlowLayout`, `ShortcutBar` / `Footer` with multi-key `KeyChord` bindings, optional `VimModalController`, `StreamTerminalBackend` (SSH/WebSocket adapter), and `.debugInspector(isPresented:)`.
  - Hierarchical `Tree` and virtualized 2D `Table` with column sorting, row/cell selection, and inline cell editing with parameterized SQLite transactions.
  - **Ratatui-Grade Visualizations & Native Images**: `BarChart` (vertical & horizontal with 1/8th fractional Unicode blocks), `Canvas` (2×4 sub-pixel Braille matrix `U+2800..U+28FF` with Bresenham lines, circles, and mathematical curve plotting), `Gauge`, `Sparkline`, and `Image` (`PixelBitmap` with half-blocks, cached Kitty Graphics with `a=d` cleanup, iTerm2 OSC 1337, Sixel, `tmux` passthrough, and cross-platform PPM/BMP decoding).
  - **Bubble Tea Parity Spinners**: `Spinner` with multi-frame presets (`.dots`, `.line`, `.pulse`, `.arc`, `.meter`).
- **Modern Terminal Protocols, Inline Mode & Text Selection**:
  - Full-screen alternate buffer AND scrollback-preserving inline viewports (`ViewportMode.inline`, `.inlineAuto(maxHeight:)`, and `TerminalApplication.insertBefore(_:)`).
  - Framework-level mouse drag text selection (double-click word, triple-click line, highlight overlay, OSC-52 copy) plus OSC-52 clipboard read & write, OSC-8 hyperlinks, OSC-9/99/777 desktop notifications, OSC-9;4 taskbar progress, OSC-66 text sizing, OSC-133 shell integration, `CSI ? 2031 h` live dark/light mode switching, and Mode `2027` grapheme clustering.
  - SGR 1006 mouse tracking, Kitty / CSI u extended keyboard protocol, bracketed paste (`CSI ? 2004 h/l`), focus reporting (`CSI ? 1004 h/l`), and Windows ConPTY/WinSDK support.
- **Headless Testing, Asciinema & High-Resolution Screenshot Engine (`SwiftTUITesting`)**:
  - Drive any `View` in unit tests via [`TestHarness`](Sources/SwiftTUITesting/TestHarness.swift) with synthetic keyboard/mouse events and buffer assertions.
  - Export pixel-perfect macOS Terminal PNG screenshots via [`TerminalScreenshotRenderer`](Sources/SwiftTUITesting/TerminalScreenshotRenderer.swift), vector SVG documents cross-platform, or **Asciinema v2 (`.cast`)** recordings via [`AsciinemaRecorder`](Sources/SwiftTUITesting/AsciinemaRecorder.swift).

---

## Quick Start

### 1. Run the `SwiftTUIGallery` Component Catalog (All Views Preview)

Preview every implemented view and control in an interactive multi-pane showcase:

```bash
# Launch interactive gallery:
swift run SwiftTUIGallery

# Jump directly to a category:
swift run SwiftTUIGallery typography
swift run SwiftTUIGallery layout
swift run SwiftTUIGallery inputs
swift run SwiftTUIGallery "Tree & Table"
swift run SwiftTUIGallery charts
swift run SwiftTUIGallery modals
swift run SwiftTUIGallery navigation

# Render a headless text snapshot to stdout:
swift run SwiftTUIGallery --snapshot

# Save high-resolution PNG screenshot:
swift run SwiftTUIGallery --screenshot gallery.png
```

### 2. Run the `SwiftGrip` SQLite IDE

```bash
# Launch with the built-in relational e-commerce demo database:
swift run SwiftGrip

# Open or create a local SQLite database file:
swift run SwiftGrip path/to/database.sqlite

# Render a headless text snapshot to stdout:
swift run SwiftGrip --snapshot

# Save high-resolution PNG screenshot:
swift run SwiftGrip --screenshot swiftgrip.png
```

### 3. Run the Test Suite

```bash
CLANG_MODULE_CACHE_PATH=/tmp/clang-module-cache swift test --disable-sandbox
```

### Minimal `SwiftTUI` App Example

```swift
import SwiftTUI

struct CounterApp: App {
    var body: some Scene {
        WindowGroup {
            CounterView()
        }
    }
}

struct CounterView: View {
    @State private var count = 0
    @State private var query = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text("SwiftTUI Counter: \(count)")
                .bold()
                .foregroundStyle(.brightCyan)

            HStack(spacing: 2) {
                Button("Increment (+)") { count += 1 }
                Button("Decrement (-)") { count -= 1 }
            }

            TextField("Type SQL keyword...", text: $query)
                .autocomplete { ctx in
                    ["SELECT", "FROM", "WHERE", "JOIN", "GROUP BY", "ORDER BY"]
                        .filter { $0.lowercased().hasPrefix(ctx.prefix.lowercased()) }
                        .map { AutocompleteItem(label: $0, insertText: "\($0) ", kind: .keyword) }
                }
        }
        .padding(1)
        .border(.rounded, color: .brightCyan, title: "Demo")
    }
}
```

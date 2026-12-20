# GenSnippets

<div align="center">
  <img src="https://img.shields.io/badge/Platform-macOS%2012.0%2B-blue" alt="macOS 12.0+">
  <img src="https://img.shields.io/badge/Swift-5.5%2B-orange" alt="Swift 5.5+">
  <img src="https://img.shields.io/badge/License-MIT-green" alt="MIT License">
  <a href="https://github.com/jaynguyen-vn/gen-snippets/releases/latest"><img src="https://img.shields.io/github/v/release/jaynguyen-vn/gen-snippets?label=Version&color=purple" alt="Latest version"></a>
</div>

<p align="center">
  <a href="https://gensnippets.lifelonglearning.dev/"><strong>Website</strong></a> ·
  <a href="https://github.com/jaynguyen-vn/gen-snippets/releases/latest"><strong>Download</strong></a> ·
  <a href="https://gensnippets.lifelonglearning.dev/privacy">Privacy</a>
</p>

<p align="center">
  <a href="https://gensnippets.lifelonglearning.dev/video/gensnippets-demo.mp4">
    <img src="docs/assets/readme-demo.jpg" alt="Typing ;sig in an email expands it into a full signature" width="880">
  </a>
  <br>
  <a href="https://gensnippets.lifelonglearning.dev/video/gensnippets-demo.mp4">▶ Watch the 38-second demo</a>
</p>

## Overview

GenSnippets is a lightweight macOS application for system-wide text expansion. It runs quietly in your menu bar, monitoring keyboard input and instantly replacing custom trigger commands with pre-defined snippets (text, images or files) across all applications.

## Features

### Core Functionality
- **System-wide Text Replacement** - Expand commands in supported macOS apps using CGEvent monitoring
- **Images & Files** - Snippets can carry images and files alongside text, such as a payment QR code or a PDF you send often
- **Category Management** - Organize snippets into custom categories with alphabetical sorting
- **Smart Command Matching** - Trie data structure provides O(m) lookup performance
- **Priority Matching** - Longer commands take precedence for accurate replacements
- **Auto-cleanup** - Automatically removes typed commands after replacement
- **Dynamic Content** - Insert the clipboard, dates, times and more with [keywords](#smart-keywords)
- **Security Buffer** - 15-second timeout prevents accidental replacements of old inputs
- **Browser Compatibility** - Specialized timing adjustments for Discord, Chrome, and other web browsers

### User Interface
- **Three-Column Layout** - Intuitive category list, snippet list, and detail view
- **Menu Bar Integration** - Quick access from the system menu bar with snippet count
- **Native macOS Design** - Built with SwiftUI for a seamless experience
- **Stays Out of the Way** - Lives in the menu bar; the Dock icon only shows while the main window is open
- **Quick Search** - Press Cmd+Option+E by default. Star a snippet to pin it above recently used commands.
- **Customizable Shortcut** - Change the Quick Search hotkey in Settings

### Data Management
- **Local-only Data** - Everything is stored on your Mac: snippets in UserDefaults with batch saving, images and files in Application Support
- **Backup & Restore** - Save portable JSON with images, documents and file attachments. Keep up to seven local versions.
- **Privacy-First** - Your snippets never leave your device; the only network request is the daily update check
- **Optimized Storage** - Caching layer with batch operations for performance

### Advanced Features
- **Auto-Update** - Built-in Sparkle integration checks GitHub for updates about once a day
- **Usage Tracking** - Command-based usage tracking for accurate statistics
- **Insights Dashboard** - Monitor snippet usage patterns and analytics
- **Multi-language Support** - Localization infrastructure ready for expansion
- **Accessibility Integration** - Full macOS accessibility permission handling
- **Performance Optimized** - Trie-based matching with memory-efficient caching
- **Batch Operations** - Efficient batch saving and loading for large snippet collections

### Smart Keywords

Keywords are replaced when a snippet expands. Use **Insert** in the snippet editor to add one.

| Keyword | Inserts |
|---------|---------|
| `{clipboard}` | Current clipboard content |
| `{upper}` / `{lower}` | Clipboard content in UPPERCASE / lowercase |
| `{cursor}` | Places the cursor here after insertion (text-only snippets) |
| `{time}` | Current time (HH:mm:ss) |
| `{time:short}` | Current time (HH:mm) |
| `{dd/mm}` | Date as DD/MM |
| `{dd/mm/yyyy}` | Date as DD/MM/YYYY |
| `{mm/dd/yyyy}` | Date as MM/DD/YYYY (US) |
| `{yyyy-mm-dd}` | Date as YYYY-MM-DD (ISO) |
| `{datetime}` | Current date and time |
| `{date-iso}` | Full ISO 8601 timestamp |
| `{weekday}` | Day name (Monday, Tuesday…) |
| `{month}` | Month name (January, February…) |
| `{timestamp}` | Unix timestamp in seconds |
| `{uuid}` | Unique identifier |
| `{random:min-max}` | Random number in a range, e.g. `{random:1-100}` |
| `{random-number}` | Random number from 1 to 1000 |

### Metafields (Dynamic Fields)

Custom placeholders that prompt for input:
- `{{field}}` - Prompts for a value before insertion
- `{{field:default}}` - Prompts with a pre-filled default value
- Live preview shows the result as you type
- Perfect for templates with variable content

## Installation

### Download

1. Download the latest DMG from [Releases](https://github.com/jaynguyen-vn/gen-snippets/releases)
2. Open the DMG and drag **GenSnippets** to your Applications folder
3. Since the app is not notarized with Apple, macOS Gatekeeper will block it on first launch. To allow it, use **one** of these methods:

   **Option A — GUI (recommended):**
   - Double-click GenSnippets — you'll see a warning dialog, click **Done** (or **Cancel**)
   - Open **System Settings → Privacy & Security**
   - Scroll down to the **Security** section — you'll see *"GenSnippets" was blocked from use because it is not from an identified developer*
   - Click **Open Anyway** and confirm

   **Option B — Terminal:**
   ```bash
   xattr -cr /Applications/GenSnippets.app
   ```

4. Open GenSnippets — it will ask for **Accessibility** permission
5. Grant permission in **System Settings → Privacy & Security → Accessibility**
6. **Quit and reopen** GenSnippets for the permission to take effect

You only need to do this once. After that, GenSnippets updates itself: it checks for new versions about once a day and asks before installing one.

### Requirements
- macOS 12.0 (Monterey) or later
- Xcode 16 or later (for building from source)

### Building from Source

1. Clone the repository:
```bash
git clone https://github.com/jaynguyen-vn/gen-snippets
cd gen-snippets
```

2. Open in Xcode:
```bash
open GenSnippets.xcodeproj
```

3. Set your signing team: select the **GenSnippets** target, open **Signing & Capabilities**, and pick your own **Team**. The project is set up with the maintainer's team, whose certificate you won't have.

4. Build and run:
   - Select the "GenSnippets" scheme
   - Press `⌘R` to build and run

> **Tip:** Quit any installed copy of GenSnippets before running your build. Two running copies both watch the keyboard, so every snippet would expand twice.

Or build from command line (after setting your team):
```bash
# Debug build
xcodebuild -project GenSnippets.xcodeproj -scheme "GenSnippets" -configuration Debug build

# Release build
xcodebuild -project GenSnippets.xcodeproj -scheme "GenSnippets" -configuration Release build

# Run the app (path may vary based on build settings)
open ~/Library/Developer/Xcode/DerivedData/GenSnippets-*/Build/Products/Debug/GenSnippets.app
```

### Running tests

```bash
xcodebuild -project GenSnippets.xcodeproj -scheme GenSnippets -destination 'platform=macOS' test
```

The hosted test bundle skips normal app startup, including keyboard monitoring, hotkeys, updates and cleanup of library files. Storage tests use temporary folders and separate preferences. Before release, also test focus changes, rapid typing, clipboard restoration and Esc in real text fields on macOS 12 and a current macOS version.

## Getting Started

### First Launch

1. **Create Your First Snippet**:
   - Click the "+" button in the snippet list (or press `⌘N`)
   - Enter a command trigger (e.g., `!email`)
   - Enter the replacement text (e.g., `john.doe@example.com`)
   - To include an image or a file, use **Add Image** or **Add File** in the editor (images can also be pasted or dragged in)
   - Click "Add Snippet"

2. **Test It Out**:
   - Open any application (TextEdit, Safari, etc.)
   - Type your command trigger
   - Watch it instantly replace with your snippet!

### Control automatic expansion

Use commands of 2–50 characters. Choose a unique trigger. If both `;em` and `;email` exist, the shorter command can expand before you finish typing the longer one. The editor warns about this overlap.

- Use **Pause** from the menu bar or Settings for 5 minutes, 30 minutes or until you choose **Resume**.
- In **Settings → Excluded Apps**, select **Add App…** to disable automatic expansion in specific apps. Quick Search stays available while paused or excluded.
- In a supported text field, press **Esc** within three seconds of a typed plain-text expansion to put the trigger back. Do this before typing anything else or clicking. This requires macOS Accessibility support for reading and replacing the exact range. It skips files, rich text, prompts, custom cursor placement and manual inserts. The app also receives Esc.
- Quick Search uses **↑**, **↓** and **Enter** to insert the selected snippet. Use the star to toggle a favorite. Recent usage follows the command, while favorites follow the snippet ID.

### Organizing Snippets

Categories help you organize related snippets:
- Create categories for different contexts (Work, Personal, Code, etc.)
- The "Uncategory" is always available for miscellaneous snippets
- Deleted categories automatically move their snippets to Uncategory

## Usage Examples

### Email Templates
- Command: `!sig` → Your full email signature
- Command: `!thanks` → "Thank you for your time and consideration."

### Code Snippets
- Command: `!lorem` → Lorem ipsum placeholder text
- Command: `!todo` → "// TODO ({yyyy-mm-dd}): " (inserts today's date)

### Frequent Phrases
- Command: `!addr` → Your full address
- Command: `!phone` → Your phone number

### Dynamic Content
- Command: `!timestamp` → "Log entry {timestamp}" (inserts Unix timestamp)
- Command: `!template` → "Dear {cursor}," (positions cursor after insertion)
- Command: `!paste` → "{clipboard}" (inserts current clipboard content)
- Command: `!log` → "[{time}] {uuid}: " (inserts time and unique ID)
- Command: `!today` → "Date: {dd/mm/yyyy}" (inserts today's date)
- Command: `!shout` → "{upper}" (pastes the clipboard in uppercase)

### Images & Files
- Command: `!qr` → Your payment QR code (image)
- Command: `!cv` → Your resume as a PDF (file)

### Metafields (Dynamic Input)
- Command: `!hello` → "Hello {{name}}, welcome to {{company}}!"
  - Prompts for "name" and "company" values before insertion
- Command: `!email` → "Hi {{name:John}}, ..."
  - Prompts with "John" as the default value for "name"
- Command: `!meeting` → "Meeting with {{client}} on {{date}} at {{time:10:00 AM}}"
  - Mix of required and default-value fields

## Configuration

### Settings Options

- **Start at Login** - Launch GenSnippets when you start your Mac
- **Menu Bar Icon** - Show or hide the menu bar icon
- **Search Snippets** - Global shortcut for Quick Search (default: Cmd+Option+E)

### Updates

- **Check for Updates…** is in the GenSnippets app menu, shown while the main window is open.
- Automatic checks are on by default. To turn them off, quit GenSnippets and run:
  ```bash
  defaults write Jay8448.Gen-Snippets SUEnableAutomaticChecks -bool false
  ```

### Backup and recovery

Open **Backup/Restore Data** in the Categories toolbar. Daily Backups is on by default while the app runs. The seven most recent daily and pre-restore copies share one local history. Turning off daily backups keeps the existing files. **Clear Library** also leaves backups in place.

- **Export to File…** saves categories, snippets and attachment bytes. Save a separate copy outside this Mac for recovery after device loss. The JSON is unencrypted. Protect it like the original files.
- **Restore Version…** or **Choose File…** previews a full replacement. Check both counts before confirming. GenSnippets tries to save your current library first. If this fails, cancel to keep your current data or explicitly choose to proceed without a safety copy.
- **Import Shared Snippets** adds selected snippets with conflict resolution. Use this when you want to keep unrelated snippets. Use the updated app on both Macs for file attachments.
- Older exports may reference files on the original Mac. If a file is missing, reopen the library on that Mac, reattach the missing item and export again. A JSON file containing only a path cannot reconstruct the file.
- Backups cover library content. Preferences, favorites and usage history stay on the current Mac.

### Data Storage

Local data is stored in:
```
~/Library/Preferences/Jay8448.Gen-Snippets.plist    # Snippets, categories, settings
~/Library/Application Support/GenSnippets/RichContent/  # Images, inline documents and files
~/Library/Application Support/GenSnippets/Backups/      # Daily and pre-restore copies
```

Moving the app to the Trash leaves these behind. To remove GenSnippets completely, remove the preferences file and both folders after saving anything you need.

## Architecture

### Technology Stack
- **Language**: Swift 5.5+
- **UI Framework**: SwiftUI
- **Platform**: macOS 12.0+
- **Storage**: UserDefaults (local only, JSON format)
- **Dependencies**: [Sparkle 2.x](https://sparkle-project.org/) for auto-updates

### MVVM + Service Layer Design

**Services** handle business logic (singletons, thread-safe):
- **TextReplacementService**: Core engine with a reversed-command trie for O(k) suffix matching (k = longest command length)
- **LocalStorageService**: Batch-optimized UserDefaults with caching
- **BackupHistory** manages daily versions and pre-restore copies. Backups and shared snippets use the same attachment codec.
- **MetafieldService**: Dynamic placeholder parsing and input dialog
- **RichContentService**: Sequential image/file/URL insertion (file-based storage)
- **ClipboardPasteCoordinator**: Preserves the user clipboard and safely defers/replays physical Cmd+V during synthetic paste operations
- **EdgeCaseHandler**: App-specific timing (Discord, browsers, IDEs, terminals, Ghostty)
- **ShareService**: Import/export with conflict resolution
- **SandboxMigrationService**: Handles transition from sandboxed to non-sandboxed environment

**ViewModels** manage UI state (@Published, reactive):
- **LocalSnippetsViewModel**: Snippet CRUD + batch operations
- **CategoryViewModel**: Category management with alphabetical sorting

**Views** use SwiftUI with Design System tokens (DS*):
- ThreeColumnView, SnippetDetailView, AddSnippetSheet, etc.

For detailed architecture: see [docs/system-architecture.md](docs/system-architecture.md)

## Documentation

Complete developer documentation in `docs/`:

- **[Project Overview & PDR](docs/project-overview-pdr.md)** - Vision, features, requirements, roadmap
- **[Codebase Summary](docs/codebase-summary.md)** - Directory structure and LOC breakdown
- **[Code Standards](docs/code-standards.md)** - Swift conventions, naming, patterns, design system usage
- **[System Architecture](docs/system-architecture.md)** - MVVM design, data flow, threading, event system
- **[Project Roadmap](docs/project-roadmap.md)** - Version history, upcoming plans, technical debt
- **[Deployment Guide](docs/deployment-guide.md)** - Build, code signing, DMG creation, release process

## Promo Video

`promo-video/` is the [Remotion](https://www.remotion.dev/) project behind the demo video. The music and sound effects are not committed because Mixkit's license does not allow redistributing them, so fetch them before rendering:

```bash
cd promo-video
npm install
npm run fetch-audio      # needs curl and ffmpeg
npm run render           # 16:9 → out/gensnippets-promo.mp4
npm run render:vertical  # 9:16 → out/gensnippets-promo-vertical.mp4
```

`npm run dev` opens Remotion Studio for previewing.

## Contributing

Contributions welcome! Please see [CONTRIBUTING.md](CONTRIBUTING.md) for:
- Development setup (see docs/)
- Pull request process
- Reporting issues

**Before Contributing:**
1. Read [Code Standards](docs/code-standards.md)
2. Read [System Architecture](docs/system-architecture.md)
3. Follow MVVM + Service Layer patterns
4. Keep files <400 LOC, views <300 LOC

## License

GenSnippets is released under the MIT License. See [LICENSE](LICENSE) for details.

## Acknowledgments

- Built for the macOS community
- Thanks to all contributors and users
- Special thanks to the SwiftUI team for the amazing framework

## Support

- **Issues**: [GitHub Issues](https://github.com/jaynguyen-vn/gen-snippets/issues)
- **Email**: truongnd0001@gmail.com

---

<div align="center">
  Made for productivity enthusiasts
</div>

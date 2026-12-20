# GenSnippets: System Architecture

**Architecture Pattern:** MVVM + Service Layer with Event-Driven Communication
**Concurrency Model:** Mixed DispatchQueue + NSLock + CGEvent system thread
**Storage:** UserDefaults (JSON) with batch coalescing
**Current Version:** 2.11.0
**Last Updated:** December 20, 2026

---

## High-Level Architecture

```
┌─────────────────────────────────────────────────────────────┐
│                   User Interface Layer (SwiftUI)            │
│  ContentView → ThreeColumnView → Detail/Search/Settings      │
└────────────────────┬────────────────────────────────────────┘
                     │ @Published / @Binding
                     ↓
┌─────────────────────────────────────────────────────────────┐
│             View Model Layer (Observable)                    │
│  LocalSnippetsViewModel ← CategoryViewModel                  │
│  (Manages UI state, snippet CRUD)                           │
└────────────────────┬────────────────────────────────────────┘
                     │ NotificationCenter Events
                     ↓
┌─────────────────────────────────────────────────────────────┐
│           Service Layer (Singletons, Thread-Safe)            │
│                                                              │
│  ┌──────────────────────────────────────────────────────┐  │
│  │  Text Replacement Core                              │  │
│  │  ├─ TextReplacementService (CGEvent tap)            │  │
│  │  ├─ CommandMatcher (reversed trie)                  │  │
│  │  ├─ MetafieldService ({{key:default}})             │  │
│  │  ├─ RichContentService (images, files, URLs)        │  │
│  │  └─ ClipboardPasteCoordinator (lease + replay)      │  │
│  └──────────────────────────────────────────────────────┘  │
│                                                              │
│  ┌──────────────────────────────────────────────────────┐  │
│  │  Data & Integration Services                         │  │
│  │  ├─ LocalStorageService (UserDefaults + caching)     │  │
│  │  ├─ ShareService (import/export)                     │  │
│  │  └─ BackupHistory (local version retention)          │  │
│  └──────────────────────────────────────────────────────┘  │
│                                                              │
│  ┌──────────────────────────────────────────────────────┐  │
│  │  System Integration Services                         │  │
│  │  ├─ AccessibilityPermissionManager                   │  │
│  │  ├─ GlobalHotkeyManager (Carbon keyboard)            │  │
│  │  ├─ EdgeCaseHandler (app-specific timing)            │  │
│  │  ├─ BrowserCompatibleTextInsertion                   │  │
│  │  ├─ LocalizationService (en/vi)                      │  │
│  │  └─ UpdaterService (Sparkle auto-update)             │  │
│  └──────────────────────────────────────────────────────┘  │
└────────────────────┬────────────────────────────────────────┘
                     │
                     ↓
┌─────────────────────────────────────────────────────────────┐
│         Data Persistence Layer (UserDefaults)               │
│  ~/Library/Preferences/Jay8448.Gen-Snippets.plist           │
│  Keys: localSnippets, localCategories, snippetUsageData_v2  │
└─────────────────────────────────────────────────────────────┘
```

---

## Component Interactions

### Text Replacement Pipeline

1. `ExpansionPreferences` tracks the active process, pause deadline, excluded bundle IDs and Quick Search visibility. Changing the policy resets typed input. The event tap ignores synthetic keys and checks the cached policy before translating a key.
2. [InputBuffer](../GenSnippets/Services/InputBuffer.swift) keeps up to 50 characters for 15 seconds. Clicks, navigation, shortcuts and application changes end a sequence. [CommandMatcher](../GenSnippets/Services/CommandMatcher.swift) walks a reversed trie to find the longest complete suffix. A shorter prefix can expand before the next key arrives, so editors warn about overlapping triggers.
3. [TextReplacementService](../GenSnippets/Services/TextReplacementService.swift) starts one expansion at a time. It checks the original process, input revision and secure input before posting backspaces and pasting. Stopping an interrupted sequence cannot retract events already delivered to another process.
4. Plain text and [rich content](../GenSnippets/Services/RichContentPaste.swift) share the clipboard coordinator. A lease preserves clipboard formats, detects external writes and defers a physical Cmd+V during temporary clipboard ownership. Replay checks the destination again.
5. [ExpansionUndo](../GenSnippets/Services/ExpansionUndo.swift) allows Esc for three seconds after an eligible typed plain-text paste. Another key or click invalidates it. Undo requires the same focused Accessibility element, caret and exact UTF-16 text range. Native Cmd+Z remains available.

### Quick Search and fields

[SnippetRanking](../GenSnippets/Models/SnippetRanking.swift) groups favorites by snippet ID, then recent commands and remaining matches. Selection follows the current ID across edits. Explicit search remains available while automatic expansion is paused or excluded.

Quick Search and the metafield panel capture the initiating app and, when available, its focused Accessibility element. [ExpansionTarget](../GenSnippets/Services/ExpansionTarget.swift) can reactivate that app when GenSnippets owns focus. Switching to a third app cancels insertion. A new search invalidates the previous session.

`MetafieldService` extracts each trimmed key once. Preview and insertion replace the ranges in the original template from end to start. Dollar signs, backslashes and other field names inside a supplied value stay literal during this pass.

## Threading and events

| Owner | Responsibility |
|---|---|
| Main thread | Workspace changes, pause timers, SwiftUI state, panels and hotkeys |
| TextReplacementService | Build immutable matcher snapshots on a serial queue. Protect snapshot publication, input revision, buffer and expansion phase with a lock. Perform paste work off the event tap. |
| LocalStorageService | Serialize cached reads, writes, revision checks and delayed saves on one queue. Coalesce routine writes for 0.5 seconds. |
| BackupHistory | Serialize file I/O, retention and recovery copies in an actor. AutomaticBackupService publishes status on the main actor. |

`SnippetsUpdated` supplies a new snapshot for expansion. `SnippetUsageUpdated` reports command usage. Share imports and full restores post `RefreshData`. A full restore sets `fullRestore` in userInfo to clear obsolete selections. `RefreshAllData` reloads the library after clearing it, and `UpdateSearchShortcut` re-registers the shortcut.

## Data models and persistence

[Snippet](../GenSnippets/Models/Snippet.swift) and [Category](../GenSnippets/Models/Category.swift) are encoded in UserDefaults under `localSnippets` and `localCategories`. Deleting a category clears the associated category IDs. [Usage](../GenSnippets/Models/SnippetUsage.swift) and favorites use separate keys.

- [LocalStorageService](../GenSnippets/Services/LocalStorageService.swift) blocks routine writes and orphan cleanup if the library cannot be decoded or validated. On a successful load, cleanup considers unreferenced managed files from earlier launches only.
- [LibraryBackup](../GenSnippets/Services/LibraryBackup.swift) writes format 2.0 atomically. [PortableAttachments](../GenSnippets/Services/PortableAttachments.swift) embeds images, files and inline RTFD as Base64 and supports legacy local references under the attachment directory. Share imports use the same codec and merge snippets with new IDs.
- A full restore previews validated data, checks the library revision and normally writes a recovery copy first. Skipping a failed recovery copy requires a separate confirmation. Import stages unique files and removes them on failure. The storage queue checks the revision again before replacing the library.
- [BackupHistory](../GenSnippets/Services/AutomaticBackupService.swift) retains the seven newest managed daily and pre-restore versions combined. Daily backups default to on for a nonempty library. Clearing the library leaves backup files intact. Backups omit settings, favorites and usage.

---

## Security Architecture

### Sandbox Status (App Sandbox Disabled since v2.7.1)

**Previous (v2.6 and earlier):** Full App Sandbox enabled with entitlements
**Current (v2.7.1+):** App Sandbox disabled for improved compatibility

**Access Available:**
- Full home directory read/write (~/Documents, ~/Desktop, etc.)
- UserDefaults access
- Clipboard read/write
- System Events (keyboard simulation)
- Accessibility framework (permission required)
- Pasteboard access (NSPasteboard)
- Unrestricted file access (no container restrictions)

**Note:** Sandbox was disabled to improve compatibility with various terminal emulators (iTerm2, Ghostty) and system applications. The app still runs with Hardened Runtime enabled for security.

### Data Protection

Snippets stay local. Sparkle checks for app updates. The app stores JSON in preferences and keeps attachment files and backup versions under `~/Library/Application Support/GenSnippets/`. Backups and share files are unencrypted and include attachment contents. Treat them as copies of the underlying documents.

### Accessibility Permission Safety

- Users must explicitly grant permission (can't be automated)
- Permission check happens on every app launch
- Revocation immediately disables text replacement
- No automatic re-request (respects user intent)

---

## Performance Characteristics

### Latency Budget (Target: <100ms end-to-end)

| Stage | Latency | Notes |
|---|---|---|
| CGEvent capture | <1ms | System kernel level |
| Buffer append | <0.1ms | NSLock + array append |
| Trie search | <5ms | O(m) where m=command length |
| Metafield prompt | 50-100ms | User dialog appears |
| Keyword replacement | <2ms | Regex match + replacement |
| RichContent insertion | 100-300ms | Multiple CGEvent + delay |
| Delete command | <10ms | N × backspace CGEvent |
| Total (plain text) | <50ms | Typical fast path |
| Total (with metafield) | 100-150ms | Includes user dialog |
| Total (with image) | 200-400ms | Includes image base64 decode |

### Memory Usage

| Component | Typical | Peak |
|---|---|---|
| App base | 20MB | 25MB |
| Snippet cache (500) | 5MB | 8MB |
| Usage tracking (500) | 2MB | 3MB |
| UI/SwiftUI | 15MB | 20MB |
| **Total (500 snippets)** | **42MB** | **56MB** |
| **Total (1000 snippets)** | **60MB** | **80MB** |

### Optimization Strategies

1. **Trie caching** rebuilds the snapshot when the snippet library changes
2. **Snippet Sorting:** Sorted by length (longest first) for priority matching
3. **Regex Compilation:** Cached once per keyword pattern
4. **Date Formatter:** Singleton cached instances
5. **Batch Saves:** 0.5s coalescing prevents excessive UserDefaults writes
6. **Lazy Loading:** Views load snippet details only when displayed

---

## Error Recovery

### CGEvent Tap Failure

```
CGEvent tap crashes/fails
  ↓
EventTap callback error detected
  ↓
Stop current event tap
  ↓
Exponential backoff:
  - 1st retry: wait 1s
  - 2nd retry: wait 2s
  - 3rd retry: wait 4s
  - ...
  - Max wait: 10s
  ↓
Attempt reinit with new tap
  ↓
Log to console if repeated failures
Notify user via alert if repeated
  ↓
User manually restart app if needed
```

### Permission Loss Recovery

```
Accessibility permission revoked by user
  ↓
CGEvent tap fails
  ↓
AccessibilityPermissionManager detects
  ↓
Post "accessibilityPermissionDidChange" event
  ↓
SettingsView shows prompt
  ↓
User re-grants permission
  ↓
TextReplacementService restarts
```

---

## Deployment Architecture

### App Signing & Distribution

```
Developer Build
  │
  ├─→ Sign with Team ID
  │   (project.pbxproj configuration)
  │
  ├─→ Create DMG (create-dmg)
  │
  ├─→ Sign DMG with EdDSA (Sparkle)
  │
  ├─→ Generate appcast.xml
  │   (version, signature, download URL)
  │
  └─→ GitHub Release
      (DMG attachment + appcast.xml push)
```

### Auto-Update Flow (Sparkle)

```
App Launch
  │
  └─→ UpdaterService (SPUStandardUpdaterController)
      │
      ├─→ Fetch appcast.xml from GitHub
      │   (raw.githubusercontent.com)
      │
      ├─→ Compare MARKETING_VERSION vs appcast version
      │
      ├─ NO UPDATE → Silent, no action
      │
      └─ UPDATE AVAILABLE
          │
          └─→ Show update dialog (Sparkle UI)
              │
              ├─ "Install Update" → Download DMG
              │   → Verify EdDSA signature
              │   → Extract & replace app
              │   → Restart
              │
              ├─ "Remind Me Later" → Check again later
              │
              └─ "Skip This Version" → Ignore this version
```

---

## Recent Architectural Changes (v2.7+)

1. ✓ **App Sandbox Disabled (v2.7.1)** - Improved compatibility with terminals and system apps
2. ✓ **Image Storage Migration (v2.8.0)** - Base64 → file-based for better performance
3. ✓ **Keystroke Hang Fixes (v2.8.1)** - Support for iTerm2 and Ghostty terminals
4. ✓ **Terminal List Sync (v2.8.1)** - EdgeCaseHandler now synced with TextReplacementService
5. ✓ **Clipboard Race Condition Fix (v2.8.2)** - Improved clipboard access timing and error recovery
6. ✓ **Event Tap Timeout Recovery (v2.8.2)** - Enhanced event tap timeout detection and recovery

## Recent Architectural Changes (v2.9.0-v2.9.8)

7. ✓ **Sparkle Auto-Update (v2.9.0)** - In-app update via Sparkle 2.x with EdDSA signing
8. ✓ **Release Script (v2.9.0)** - Automated DMG creation, signing, appcast generation, GitHub release
9. ✓ **Background Mode (v2.9.6)** - Auto-enter background mode when launched as login item
10. ✓ **Startup Snippet Loading (v2.9.7)** - Load snippets on startup for background mode text replacement
11. ✓ **Window Management (v2.9.8)** - Create fresh window when opening app after login-item background launch
12. ✓ **Clipboard Lease Coordination (v2.10.7)** - Serialize expansions, preserve full clipboard, defer/replay physical Cmd+V without shortening terminal-safe timing

## Future Architectural Improvements (v3.0+)

1. **Integration coverage** — exercise live keyboard input, clipboard timing and Accessibility across supported macOS versions. Hosted tests disable startup services and use isolated storage.
2. **iCloud Sync Completion** - Complete partial implementation
3. **CloudKit Integration** - Optional cloud backup
4. **Snippet Marketplace** - Sharing & discovering snippets
5. **SwiftData Migration** - Replace UserDefaults with SwiftData (if targeting macOS 14+)
6. **Concurrent Rendering** - SwiftUI renderingMode optimizations
7. **Accessibility Improvements** - VoiceOver, keyboard navigation

---

**Last Updated:** December 20, 2026
**Maintainer:** Jay Nguyen
**Current Version:** 2.11.0

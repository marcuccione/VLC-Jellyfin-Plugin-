# VLC Jellyfin Plugin

A single-file VLC Lua extension that fetches metadata from [TMDB](https://www.themoviedb.org/) and renames the video you are currently playing into a filename format [Jellyfin](https://jellyfin.org/) recognizes.

It exists because the alternatives were subscription-based, abandoned, or both. It is free, has no account, no telemetry, and no server — the whole plugin is one Lua file (version 4.0) that talks to TMDB and renames a file on your disk.

Although the `descriptor()` credits `ChatGPT` as author, it was really more than one model that assisted me with my desired outcome. Therefore, I suggest reading the code before pointing it at a library you care about, and try it on copies first.

---

## Features

- **Two modes: TV Shows and Movies.** The dialog swaps between a TV field set (season, episode, episode title) and a movie field set (release year). The last mode used is remembered.
- **Reads the filename.** Detects `S01E02` / `S1E2` and `1x02` episode markers, takes the show name from the text before the marker, and falls back to the parent folder — stepping one level up out of `Season 1`, `Season.01`, or `Specials` folders. A year in parentheses such as `The.Office.(2005).S01E01` is picked up as the year.
- **Parses movie names.** Cuts at the last plausible year (1880 up to next year) or, if there is no year, at a quality tag (`2160p`, `1080p`, `720p`, `480p`, `BluRay`, `BDRip`, `BRRip`, `WEBRip`, `WEB-DL`, `DVDRip`, `HDTV`). MakeMKV `_t1` suffixes and `[tmdbid-12345]` tags are stripped.
- **TMDB lookup.** Searches by title with an optional year, offers up to 8 results, and fills in the official name and the episode title.
- **TMDB links.** Paste or copy a `themoviedb.org/tv/...` or `/movie/...` link and the plugin reads the ID from it. A link decides the mode too, and a `/season/1/episode/4` link fills in season and episode (warning you if they disagree with the filename).
- **Preview before acting.** The dialog shows the current path, the folder (never changed), and the new filename — or what is still missing.
- **Careful with edge cases.** Never overwrites an existing file, refuses multi-episode files (`S01E01E02`, `S01E01-02`), checks the file still exists, checks the extension is a known video type, and refuses if VLC has moved to a different file since the preview.
- **Cross-platform renames.** `os.rename` on Linux and macOS; on Windows, where Lua's rename mangles non-ASCII names, playback is stopped to release the lock and the move goes through PowerShell and `.NET` with retries. Paths travel as base64.
- **Name sanitizing.** Colons become ` - `, Windows-forbidden characters (`<>:"/\|?*`) and control characters are removed, whitespace collapses, trailing dots/spaces are trimmed, leading dots are dropped, and reserved device names (`CON`, `NUL`, `COM1`, …) get a `_` prefix.

## Requirements

| Requirement | Notes |
| --- | --- |
| Desktop VLC with Lua extension support | Built on VLC 3's `vlc.dialog` API; uses VLC's bundled `dkjson` module. |
| The playing item is a **local file** | Only `file://` URIs are handled. Streams and discs are refused. |
| A file with a known video extension | `mkv`, `mp4`, `m4v`, `avi`, `mov`, `wmv`, `ts`, `m2ts`, `mpg`, `mpeg`, `webm`, `flv`, `ogm` (case-insensitive). |
| **TMDB API key or Read Access Token** | Free from [themoviedb.org/settings/api](https://www.themoviedb.org/settings/api). A 32-character key is sent as `api_key=`; anything else is treated as a v4 Read Access Token and sent as a Bearer token. |
| `curl` | Used for every TMDB request (`-sL --max-time 15`). |
| A clipboard tool | Only for the link-from-clipboard feature: `pbpaste` (macOS), `wl-paste` / `xclip` / `xsel` (Linux), PowerShell (Windows). Without one, paste the link into the box. |
| PowerShell | Windows only, for the file move and clipboard read. |

## Installation

1. Save the file under a normal name, e.g. `jellyfin_renamer.lua`. The file in this repository is literally named `.lua` — a hidden dotfile on Linux and macOS, and a download may land as such. Rename it so the base name is something you recognize and the extension is `.lua`.
2. Put it in VLC's **extensions** folder:

   | OS | Folder |
   | --- | --- |
   | Windows | `%APPDATA%\vlc\lua\extensions\` |
   | macOS | `~/Library/Application Support/org.videolan.vlc/lua/extensions/` |
   | Linux | `~/.local/share/vlc/lua/extensions/` |

3. Restart VLC.
4. Open the extension from the **View** menu: **Show Metadata + Jellyfin Renamer**.

If nothing appears, check the filename ends in `.lua` and the folder is `lua/extensions` — a typo there is silent.

## Usage

1. **Play the video** in VLC and open the extension. It immediately tries to read the current file (if one is playing) and sets up the dialog.
2. Put your **TMDB key or token** in the box, or preset `TMDB_TOKEN` at the top of the file before installing. The key is saved after the first successful request.
3. Pick **TV Shows** or **Movies** if the guess is wrong and press **Switch**. Switching clears the link box, clears the fields, saves the mode, and re-reads the current file.
4. Press **Read current file and look up**. This reads the filename, fills in what it can, and searches TMDB — as long as a key is entered. With no key it only loads the fields.

   If a *new* TMDB link is on your clipboard (one not already used for a rename), this button uses it instead and skips the search: the link fills the title, year, and season/episode, and switches mode to match.
5. Check the fields. Searching already applies the first result — for TV it also fetches that episode's title. If the automatic pick is wrong, choose another in **TMDB match** and press **Use selected match**.
6. Read the **preview**, then press **Rename file**.

For TV, **Use selected match** looks up the episode title using the season and episode in the fields. If you change them afterwards, the plugin notices the episode title no longer belongs to that lookup and asks you to search again or clear it.

After a rename, VLC is still holding the old path. Open the renamed file to keep watching.

### Controls

| Control | What it does |
| --- | --- |
| Type + **Switch** | TV Shows / Movies. Clears the link box and fields, saves the mode, and re-reads the current file. |
| TMDB key / token | Password field. Saved to disk after the first successful TMDB response. **Forget key** removes it from disk and clears the field. |
| **Read current file and look up** | Reads the playing file, guesses fields from its name, then searches TMDB — or uses a fresh clipboard link if there is one. |
| Or paste TMDB link + **Paste / use link** | Uses the link in the box. If the clipboard holds a TMDB link different from the last one seen (or the box is empty), that link replaces the box contents first. |
| Show name / Movie title + **Search TMDB** | Search. The label changes with the mode. |
| TMDB match + **Use selected match** | Pick one of up to 8 results and apply it. |
| Season / Episode / Episode title | TV only. **Season 0 is Specials.** Season must be a whole number up to 9999; episode must be 1 or higher. |
| Release year | Movie only. Must be a four-digit year between 1800 and 2099. |
| Preview + **Update preview** | Recomputes the planned rename without doing it. |
| **Rename file** | Performs the rename, but only if the preview you saw is still the plan. |

Length limits: the show name is cut at 100 bytes, the movie title at 200 bytes, and the episode title so the whole base name stays within 230 bytes — always on a UTF-8 boundary.

### Mode selection is checked first

VLC dropdowns send no change event, so the action buttons compare the dropdown against the active mode before doing anything. If they differ, the button switches mode and asks you to press it again. That is deliberate, not a bug.

### Track changes

Switching to another file in VLC does not clear the fields or the preview. The plugin re-checks at rename time and refuses if VLC has moved on, so an old preview can never rename the wrong file.

## Output naming format

Files are renamed **in place**, in the same folder, keeping the original extension and its case. No folders are created and nothing is moved between folders.

**TV**

```
Show Name - S01E02 - Episode Title.mkv
```

Season and episode are zero-padded to two digits. The episode title is optional — if TMDB has none, or you clear the field, the result is `Show Name - S01E02.mkv`.

**Movie**

```
Movie Title (2017).mkv
```

Jellyfin matches these patterns, so the plugin sticks to them rather than offering alternatives.

### One-off films and specials

Standalone films and one-off specials (holiday specials, short films, book adaptations) are best treated as **movies**:

```
A Charlie Brown Christmas (1965).mkv
A Snowy Day (2016).mkv
```

Movie mode handles these today.

If you keep them under a series instead, Jellyfin expects them in a `Season 00` folder with `S00E` numbers matching your metadata provider. Where the provider has no entry for a special, Jellyfin recommends a plain descriptive filename in `Season 00` rather than an invented number, since a made-up number pulls the wrong metadata.

Note that the plugin renames in place and never moves a file, so the video must already be in the correct folder for either approach to work.

### Theatrical shorts

Golden Age theatrical shorts — Looney Tunes, Merrie Melodies, Tom & Jerry, Disney's Silly Symphonies and Mickey Mouse shorts, Woody Woodpecker, and similar — were released as short films before a feature, and the metadata providers catalogue them as **movies**, not episodes. Adding them as TV episodes is where most of the mismatches people report come from.

Keep them in a separate Jellyfin library set to the **Movies** type, and name the files like movies:

```
Knighty Knight Bugs (1958).mp4
Steamboat Willie (1928).mkv
Duck Amuck (1953).mkv
```

Group them by studio or character afterwards with Jellyfin **Collections** (Looney Tunes, Disney shorts, and so on).

The plugin's movie mode produces exactly this. The catch is what it does with a file named the way such collections usually are:

| Filename | What auto-fill produces | Correct |
| --- | --- | --- |
| `Bugs Bunny - 1958 - Knighty Knight Bugs.mkv` | Title `Bugs Bunny`, year `1958` | Title `Knighty Knight Bugs`, year `1958` |
| `Looney Tunes - Porky in Wackyland (1938).mkv` | Title `Looney Tunes`, year `1938` | Title `Porky in Wackyland`, year `1938` |

It can't tell a character or series name from a film title, so the part before the year becomes the title. **The year survives — overwrite the title field with the short's real name and press Search TMDB.** Don't trust the preview until the title is right.

Files containing several shorts in one video are not detected as compilations (the multi-episode check only looks for `S01E01`-style markers), so leave those alone or split them first.

## Settings

Settings live in `jellyfin_renamer.conf` in VLC's user data folder (`vlc.config.userdatadir()`), as three plain-text lines:

1. the TMDB key or token,
2. the last TMDB link used for a rename (so an old clipboard link isn't picked up again),
3. the mode, as `1` (TV) or `2` (Movies).

On Linux and macOS — not Windows — the file is set to `chmod 600`. **On all platforms the key is stored in plain text**, so keep that in mind on a shared machine. Use **Forget key** to remove it.

## Attribution and third-party data

This product uses the TMDB API but is not endorsed or certified by TMDB. The TMDB logo and the notice above belong to TMDB and are subject to the [TMDB API Terms of Use](https://www.themoviedb.org/api-terms-of-use). Metadata fetched through the plugin stays TMDB's — the project's license covers the project's code, not the data it retrieves.

If additional providers are added, each one's own terms and attribution requirements apply alongside the project's license.

## Roadmap

Planned work, in no particular order:

- Additional metadata providers: IMDb, TVmaze, TheTVDB, and OMDb.
- Renaming one-off titles and specials (see [One-off films and specials](#one-off-films-and-specials)).
- Handling theatrical shorts: recognizing `Series - Year - Title` and `Character - Year - Title` filename patterns, so the short's own name is used as the title instead of the series or character name, and recognizing compilation files that contain several shorts.

<!--
- A Dockerized version, so renaming can run as a service against a library folder without VLC open — the reason the project is licensed under the AGPL (see [License](#license)).
-->

## Limitations

- **One file at a time.** No batch mode; it works on whatever VLC is playing.
- **Local files only**, and only the listed video extensions.
- **Multi-episode files are not renamed.** If the name looks like `S01E01E02` or `S01E01-02`, the plugin detects it, skips the automatic search, and tells you to rename that one by hand rather than guess. Compilation files with several works in one video are not detected at all.
- **No episode marker, no episode numbers.** The plugin says so after reading the file and you type them in.
- **The folder is never changed** and no subfolders are created, so a file in the wrong place stays in the wrong place.
- **A leading series or character name in a filename is treated as the title.** For shorts and cartoons named `Bugs Bunny - 1958 - Knighty Knight Bugs.mkv`, auto-fill yields the wrong title. Fix it in the field and search again. See [Theatrical shorts](#theatrical-shorts).
- **No undo.** The rename is a plain file move. The old name only exists in the preview — copy it if you might want it back.
- **TMDB only.** No TVDB, IMDb, or local NFO reading yet (see [Roadmap](#roadmap)).
- **Matching depends on TMDB.** If two shows share a name, check the year in the match list.
- **On Windows, renaming stops playback** of the file being renamed, because the file is locked while VLC plays it.
- **Case-only renames on Windows** are allowed to target an existing name, since the filesystem is case-insensitive.
- **The key is a password field**, so a preset key and a typed key look the same.
- **No keyboard shortcuts** beyond tab order; the dialog is plain VLC widgets.
- **A copied link keeps counting as "new" until it has been used for a rename** — that's the only thing saved to disk. Use the link button and cancel, and the same link is offered again next session.

## Troubleshooting

The top line of the dialog carries status and error text; the preview carries the reason a rename isn't ready.

| Message | Cause and fix |
| --- | --- |
| `Enter a TMDB API key or Read Access Token.` | The key box is empty. |
| `The TMDB key contains invalid characters.` | Only letters, digits, `.`, `_`, `-` are accepted. A pasted key with spaces or quotes fails here. |
| `Could not start curl.` / `No response. Check curl and your connection.` | `curl` missing, or no network. |
| `TMDB sent an unreadable response.` / `VLC's dkjson module could not be loaded.` | Unexpected response, or a VLC install without the bundled JSON module. |
| `TMDB: <message>` | TMDB rejected the request, usually a bad key. |
| `Current media is not a local file.` | VLC is playing a stream or a disc. |
| `Nothing is loaded. Play a local video first.` | Nothing playing when the dialog opened. |
| `Read a local video file first.` | No file was read before the preview was built. |
| `No SxxEyy found. Enter season and episode.` | Filename has no episode marker. |
| `Multi-episode file: please rename this one by hand.` | Detected a multi-episode name. |
| `Enter a show name.` / `Enter a movie title.` | The name field is empty. |
| `Season must be a whole number (0 = specials).` / `Episode must be 1 or higher.` | Non-numeric or out-of-range season/episode. |
| `Show, season or episode changed. Look up again, or clear the episode title.` | Fields changed after the episode title was fetched. |
| `Enter the 4-digit release year.` | Year field isn't a valid four-digit year. |
| `Not a recognized video file type.` | Extension isn't in the supported list. |
| `Destination already exists. Nothing will be overwritten.` | A file with the target name is already there. |
| `The file already has this name.` | Nothing to do. |
| `Source file not found. Read the current file again.` | File moved or deleted since it was read. |
| `VLC is now on a different file. Read the current file again.` | Playback moved on since the file was read. |
| `The plan changed. Check the new preview, then press Rename again.` | The preview you saw no longer matches the current fields. |
| `Cannot rename. See the preview for the reason.` | The preview lists what is missing. |
| `Rename failed: The file could not be renamed. Check permissions and whether it is in use.` | Permissions, a read-only folder, or the file is held open by another program. |
| `No TMDB match. Edit the name and retry.` | Nothing found — often a name still carrying release tags. |
| `Enter a name to search for.` | Name field is empty when Search is pressed. |
| `Search first, then pick a match.` | Pressed **Use selected match** before searching. |
| `Matched <name>. Enter season and episode, then Use selected match.` | TMDB matched, but season/episode are missing. |
| `Matched <name>, but no episode title.` | TMDB has no title for that season/episode, or the request failed. |
| `Paste a themoviedb.org movie or TV link.` | Link box doesn't contain a recognizable TMDB URL. |
| `Not found on TMDB.` | The ID in the link doesn't resolve. |
| `Mode switched. Check the fields, then press the button again.` | You pressed a button while the dropdown showed a different mode. Press it again. |
| `Could not update the settings file.` | VLC's user data folder isn't writable. |
| `Saved key removed.` | Confirmation that **Forget key** worked. |
| `Warning: the file was read as S01E02, not what the link says.` | The link's season/episode disagrees with the filename. Check before renaming. |
| `Renamed. Open the renamed file to play it again.` | Success — VLC still holds the old path. |

## Repository contents

| File | What it is |
| --- | --- |
| `.lua` | The entire plugin: one Lua file, `descriptor()` version 4.0, title *Show Metadata + Jellyfin Renamer*. |
| `README.md` | This file. |
| `LICENSE` | GNU Affero General Public License v3.0 or later. |
| `COPYING` | Optional: the same license text under its traditional name, if you prefer that convention. |
| `CODE_OF_CONDUCT.md` | How people are expected to behave here, and how to report a problem. |

There is no build step and nothing to install beyond the [Requirements](#requirements).

## Contributing

Issues and pull requests are welcome. Testing a change means dropping the edited `.lua` into the extensions folder and restarting VLC. Please try it on copies of media files, and mention your OS and VLC version.

Useful things if you are reading the code: nothing at file level may call a Lua standard library, because VLC scans extensions before loading them — so platform detection happens inside `activate()` from `package.config`. Requests go through `curl` rather than an HTTP library, since VLC's Lua sandbox does not provide one, and `io.popen` is used because `vlc.io` has no equivalent. `vlc.keep_alive()` is called before each request so VLC doesn't report a hung extension during a slow lookup. `vlc.io.open` is used for existence checks because it handles UTF-8 paths where `io.open` does not.

By contributing, you agree your changes are licensed under the same license as the rest of the project.

Please read the [Code of Conduct](#code-of-conduct) before opening an issue or pull request. If a contribution was written with AI assistance, say so, and make sure you have run it yourself.

## Code of Conduct

This project has a [Code of Conduct](CODE_OF_CONDUCT.md). The short version:

- **Talk about the code, not the person.** Critique the change, the filename that parsed wrong, or the naming rule — never the contributor.
- **No harassment, slurs, threats, or doxxing**, in issues, pull requests, reviews, commit messages, or anywhere else the project is discussed.
- **No political or off-topic fights** in the tracker. They will be closed.
- **Assume good faith and be patient.** This is maintained by one person, for free, in their own time. "No", "not now", and "out of scope" are complete answers.
- **Say when a contribution used AI assistance**, and don't submit code you haven't run.
- **Report problems privately**, not in a public thread. Enforcement runs from a correction through warnings and temporary restrictions to a permanent ban, at the maintainer's discretion. Severe cases — threats, harassment, doxxing — can skip straight to a ban.

The standards apply to the maintainer too. If a report is about the maintainer, use GitHub's abuse reporting form so it reaches someone else.

The full text is in [CODE_OF_CONDUCT.md](CODE_OF_CONDUCT.md).

## Disclaimer

This plugin renames files on your disk. It is provided as-is, with no warranty of any kind, express or implied, including but not limited to the warranties of merchantability, fitness for a particular purpose, and non-infringement. In no event shall the author or contributors be liable for any claim, damages, or other liability, whether in an action of contract, tort, or otherwise, arising from, out of, or in connection with the plugin or the use or other dealings in the plugin. This includes, without limitation, loss of data, misnamed files, and files moved to unexpected paths.

Some jurisdictions do not allow the exclusion of certain warranties or the limitation of liability for certain kinds of harm, so parts of the above may not apply to you. Nothing here limits liability that cannot be limited by law.

Test on a copy first, and don't point it at a library you can't restore from a backup. The plugin was written with AI assistance — its own `descriptor()` credits `ChatGPT` as author — so read the code before relying on it.

The naming rules follow Jellyfin's documented conventions, but Jellyfin's matching behaviour can change between versions.

## License

This project is licensed under the **GNU Affero General Public License v3.0 or later** (AGPL-3.0-or-later). The full text should be in [LICENSE](LICENSE) in this repository; if it isn't there yet, the canonical text is at <https://www.gnu.org/licenses/agpl-3.0.txt>.

What that means in plain terms:

- **You can use it for anything, including commercially, for free.**
- **If you distribute it — modified or not — your version must stay under AGPL-3.0-or-later**, with its source available. A closed-source fork is not permitted.
- **If you fork it and let other people use your version over a network**, those users must be offered its source too. This is the extra clause AGPL adds over the GPL, and it's the one that will apply if the project is ever Dockerized and run as a service other people reach.
- **If you fork it, the fork carries the same license.** Nobody can take this code and relicense it as proprietary.
- **There is no warranty.** See [Disclaimer](#disclaimer).

One honest caveat: neither the AGPL nor the GPL forbids anyone from charging money for copies. What they do is require that anyone who gets a copy can also get the source and pass it on for free — which is why a project licensed this way can't practically be turned into a paid closed product.

A second caveat, about who is licensing what: much of this code was generated by AI models, and under current US practice purely AI-generated material is not protected by copyright, so the project's author may hold no copyright in the bulk of the Lua file. What a person does hold is the parts they actually wrote or chose — the README, the roadmap, the design decisions, and later human edits. The license is applied to the project as a whole as a statement of intent and a community norm, and it is on that basis that forks are expected to honour it. If you make real changes, do add yourself to the copyright line; those changes are yours to license.

This is not legal advice. If the licensing matters to you commercially, have a lawyer read it.

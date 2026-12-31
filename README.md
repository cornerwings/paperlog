<img src="assets/icon.svg" width="64" height="64" alt="">


# Paper Log

A quiet place to read computer science papers, for iPad and iPhone. Native SwiftUI, PDFKit and SwiftData. No account, no server.

## Run it

Open `PaperLog.xcodeproj` in Xcode 26 and run the `PaperLog` scheme on an iOS 26 simulator or device. To run on a device, put your Apple team in `Config/Local.xcconfig`, which git ignores: `DEVELOPMENT_TEAM = ABCDE12345`. Choosing a team under Signing & Capabilities also works, but writes it into the project file.

The first launch adds ten papers to the queue. Only their metadata ships with the app; each PDF is downloaded from its author's, publisher's or university's public copy, then kept for offline reading.

## Asking questions

Choose a model in Settings: Anthropic, OpenAI, any OpenAI-compatible server (Ollama, LM Studio, a proxy of your own), or Apple's on-device model. Keys are typed in on the device and stored in its Keychain. There are none in this repository, and none should be added.

Text from the paper is sent to the service you choose, and only when you ask. The on-device model sends nothing, but sees only a few passages at a time.

Passages are numbered before they are sent, and the model is told to cite them. Those citations become links into the page. A citation to a passage that doesn't exist is dropped.

## How it is put together

`PaperCore` is a Swift package with no UI, so it can be tested on a Mac in seconds:

| Folder | Does |
| --- | --- |
| `Analysis` | Finds columns, headings, the bibliography and in-text citations from the geometry of a PDF |
| `Import` | Turns an arXiv ID, DOI or link into metadata and a PDF, through arXiv, OpenAlex and Crossref |
| `References` | Matches a printed reference to a real paper; finds relevant passages |
| `AI` | The `AIProvider` protocol, its implementations, and grounding |
| `Catalog` | The curated collection behind Discover |

`PaperLog` is the app:

| Folder | Does |
| --- | --- |
| `Model` | SwiftData models |
| `Services` | Files on disk, the library, AI settings, conversations |
| `Reader` | The page, its themes, highlights and ink, citations |
| `Margin` | Ask, Notes and References: a side panel on iPad, a sheet on iPhone |
| `Library`, `Settings`, `Design` | The rest of the interface |

Annotations live in SwiftData and are never written into the PDF. Each stores its page rectangles and its quoted text.

## Tests

```sh
cd PaperCore && swift test
# Also check the analysis against real papers in a folder of PDFs:
PAPERLOG_CORPUS=~/papers swift test

# The app, from the repository root:
xcodebuild test -project PaperLog.xcodeproj -scheme PaperLog -destination 'platform=iOS Simulator,name=<simulator>'
```

`PaperLogUITests` drives the real app with real papers, so it needs a network connection. AI is tested against a small stand-in server inside the test runner.

`swift run paperprobe -v paper.pdf`, from `PaperCore`, prints what the analyser makes of a PDF.

## Known limits

- A scanned paper with no text layer can be read and drawn on, but has no contents, citations or grounded answers.
- Reference lists in unusual formats may be split badly. The printed text is always shown beside the match.

## Reading as text

A phone opens papers as one column of text; an iPad opens the printed page. Either can switch from the menu.

`FlowBuilder` makes the text. Lines that read as sentences become prose, and whatever ink is left on the page (figures, tables, code, displayed equations) is cut out as pictures and placed where it belongs. Every piece remembers where it was printed, so highlights, citations and your place carry over between the two views.

Citations open the same card as on the page, including those inside a table or another picture. "Figure 3", "Section 4.1" and web addresses go where they say, whether or not the PDF links them, and an entry in the reference list opens its card.

It prefers showing the page to getting the text wrong:

- A paragraph with symbols that have no text behind them is shown as a picture.
- A paper with many of those, such as Chord, only opens as printed.
- Scans open as printed, because recognised text garbles symbols. You can still ask for the text.

Known gap: a small fraction inside a sentence loses its bar. Drawing and selecting a region switch to the page while you use them.

`swift run paperprobe paper.pdf -f` prints a paper as the text view would set it, and `-l -v` lists what each link in it leads to.

## What comes next

**iCloud.** The models already meet CloudKit's rules: every property has a default, relationships are optional, nothing is marked unique. Turning it on means adding the capability and a container, merging starter papers that two devices each created (match on `catalogID`), and storing imported PDFs as assets. Papers with a public URL can simply be downloaded again.

## License

[MIT](LICENSE)

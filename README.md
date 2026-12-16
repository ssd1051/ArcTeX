<p align="center">
  <img src="docs/images/icon.png" width="72" alt="ArcTeX">
</p>

<h1 align="center">ArcTeX</h1>

<p align="center">
  A fast, lightweight, full-featured LaTeX editor for macOS with <strong>live PowerPoint figure updates</strong>.
</p>
<p align="center">
  <strong>English</strong> · <a href="README.zh-CN.md">简体中文</a> · <a href="https://github.com/ssd1051/ArcTeX/releases/latest">Download for Apple silicon</a>
</p>

Revising a research paper near a submission deadline often means exporting, cropping, and uploading the same figure every time a label or layout changes.

With ArcTeX, **insert a PowerPoint slide once and keep editing it in PowerPoint**. ArcTeX automatically exports the slide to PDF, reapplies the saved crop, and updates the figure in the LaTeX manuscript. Changes to labels, colors, and layout appear directly in the live preview.

![A PowerPoint diagram changes from a single ray to a spectrum. The figure in the ArcTeX PDF follows both the new colors and the wavelength labels.](docs/demos/live-en.gif)

*Demo replay using a sample presentation and the PDF compiled by ArcTeX. The sequence is condensed.*

<details>
<summary>Workspace overview</summary>

Project files, LaTeX source, and the PDF preview share one native macOS window. Fast compilation reuses cached images and cross-references. For supported edits, the revised paragraph appears in place while the full paper compiles in the background.

![ArcTeX workspace with the project outline, LaTeX source, and a live PDF preview of a paper on prism dispersion](docs/images/workspace-en.png)

*The project outline is on the left, the source editor is in the center, and the compiled PDF is on the right. The **Edit ▾** menu beside line 25 provides access to the linked slide and its crop settings.*

</details>

## Installation

ArcTeX requires **macOS 14 or later** and **Tectonic** for LaTeX compilation. No account is required for local editing or compilation.

Install Tectonic with Homebrew.

```sh
brew install tectonic
```

### Apple silicon

Download the Mac arm64 ZIP from [Releases](https://github.com/ssd1051/ArcTeX/releases/latest), extract it, and move `ArcTeX.app` to Applications. The distributed app uses an ad hoc signature and has no Apple notarization. If macOS blocks the app from opening, build from source.

### Build from source

Install the Xcode Command Line Tools with `xcode-select --install` if needed, then run the following commands.

```sh
git clone https://github.com/ssd1051/ArcTeX.git
cd ArcTeX
./build.sh
open Build/ArcTeX.app
```

On first launch, ArcTeX opens an editable copy of *The Geometry of Light*. Tectonic may take several minutes to download packages for the first build. Use **⌘N** to create a project or **⌘O** to open a local folder or `.tex` file. For unfamiliar projects, select **Edit Only** to inspect the source before compilation. TeX can read local files.

## Live PowerPoint figure updates

Save the presentation in Microsoft PowerPoint for Mac. Grant ArcTeX permission to control PowerPoint when prompted by macOS.

### Drag a presentation into the editor

Drop a `.pptx` file onto a blank line in a `figure` environment. Select the slide, adjust the crop, and choose **Confirm**. ArcTeX saves a one-page PDF in `figures/`, inserts `\includegraphics` at the drop location, and links the figure to the slide.

![Drag Optics.pptx to line 14, select slide 2, confirm the crop, and see the new LaTeX command and PDF figure.](docs/demos/drop-en.gif)

<details>
<summary>Demo · Insert the slide currently open in PowerPoint</summary>

Place the cursor at the insertion point and select **Insert Slide** (⇧⌘P). If several presentations are open, select the one to use.

![Insert the current PowerPoint slide with the toolbar button and confirm the cropped lens diagram.](docs/demos/current-en.gif)

</details>

<details>
<summary>Demo · Replace a figure and preserve its caption and label</summary>

Drop the presentation onto an existing `\includegraphics` command to replace the figure. Its width, caption, and label stay in place.

![Replace a wavelength plot with a lens diagram while keeping the original figure options, caption, and label.](docs/demos/replace-en.gif)

</details>

<details>
<summary>Still images · Slide picker and crop controls</summary>

| 1. Select the slide | 2. Set the crop |
| --- | --- |
| ![PowerPoint slide picker with the second slide selected](docs/images/slides-en.png) | ![Crop selection around the prism diagram with the slide title excluded](docs/images/crop-en.png) |
| Drag a presentation onto a blank line in the editor. Double-click a thumbnail or press Return. To insert the slide currently displayed in PowerPoint, select **Insert Slide**. | Drag an edge or corner to adjust the crop. **Auto Crop** trims white margins. **Full Slide** restores the original frame. Select **Confirm** to insert the figure. |

</details>

### Link an existing LaTeX figure

Place the cursor inside the target `\includegraphics` command. Select **Link Slide**, choose the current slide from an open presentation, and confirm the crop. The **Edit ▾** menu appears beside the linked line.

![Link the existing setup.pdf figure to slide 2 in Optics.pptx and verify the new link in the status bar.](docs/demos/link-en.gif)

### Update a linked figure

Select **Edit ▾ → Edit in PowerPoint** beside the source line. Keep the presentation open and enable **Live Compile**. The default **Live** mode follows edits in PowerPoint. As the slide changes, ArcTeX reapplies the saved crop and updates the PDF preview when the visible figure changes. Edits outside the crop leave the preview in place. Use **Adjust Crop…** to change the visible area.

<details>
<summary>Demo · Adjust the crop after insertion</summary>

Choose **Edit ▾ → Adjust Crop…** and drag the corner handles. **Save Crop** updates the figure without changing its LaTeX reference.

![Trim white margins by dragging two corners, save the crop, and verify that the PDF shows the larger figure.](docs/demos/crop-en.gif)

</details>

<details>
<summary>Demo · Pause and resume updates for one figure</summary>

Open **PPT Links** and select the pause icon beside a figure. The manuscript keeps the previous PDF until updates resume.

![Pause the link, keep the previous spectrum in the paper, and resume to show the latest wavelength labels.](docs/demos/pause-en.gif)

</details>

### Choose when figures update

Open **PPT Links** in the status bar or **Document → PowerPoint Sync Mode**. ArcTeX remembers the selected mode.

| Mode | When ArcTeX refreshes the figure |
| --- | --- |
| **Live** | While editing in PowerPoint. Closely spaced edits are grouped. PowerPoint may briefly show its PDF export window. |
| **On Save** | After PowerPoint saves the presentation, including AutoSave. ArcTeX suspends its own presentation autosave in this mode. |
| **On Return** | When you return to ArcTeX. Leave the presentation open to combine a series of changes into one update. |
| **Manual** | When you select **Refresh Now**. Presentation autosave is controlled separately. |

<img src="docs/images/links-en.png" width="420" alt="PowerPoint Links with Live, On Save, On Return and Manual update modes">

**Autosave applies to the entire linked presentation**, including changes to other slides. It is enabled by default and resumes its previous setting when you leave **On Save**. To disable it, open **PPT Links** in the status bar and turn off **Autosave linked PowerPoint presentations**.

Slide links are stored locally. Unlinking a figure keeps its latest PDF in the project. Coauthors can compile the paper from the LaTeX sources and figure PDFs without the original presentation.

## Preview and rename figures

Select a PDF or image in **Files** to inspect it beside the source. The editor stays active, so you can revise a caption while viewing the figure. Click **Paper** to return to the manuscript at the same page and zoom level. ArcTeX supports multipage PDFs, PNG, JPEG, static SVG, and EPS files with a supported embedded preview.

![The sidebar and LaTeX source show the renamed dispersion.pdf while the right pane displays the linked prism diagram](docs/images/file-preview-en.png)

### Rename a PDF and update its references

Hover over a PDF and select the pencil icon, or right-click and choose **Rename…**. Enter a name such as `dispersion.pdf` and press Return. ArcTeX updates direct references it can resolve in `.tex` and `.ltx` files and keeps the PowerPoint link, crop, and sync state. Check paths assembled by macros or ambiguous search paths manually.

**Renaming works in one direction.** Editing a path in `\includegraphics` changes only the source. It leaves the file name and its PowerPoint link intact. To reverse a sidebar rename, rename the file again. The editor’s Undo command applies to text edits.

Right-click a file or folder for **Copy Relative Path** or **Copy Absolute Path**. For a paper shared with coauthors, use a project-relative reference such as `figures/dispersion.pdf`. An absolute path includes the location on your Mac.

### Zoom each pane independently

Hold **⌘** and scroll with the mouse wheel or two fingers over the pane to adjust. In the editor this changes the font size. Over a PDF or image it changes the preview scale. Keyboard shortcuts apply to the last active pane.

## Fast compilation and live PDF preview

**Live Compile** starts a build after a brief pause in typing. ArcTeX reuses cached images and cross-reference data to reduce repeated work. For supported edits, the revised paragraph appears at its original position before the full build finishes. The completed PDF determines pagination, figure placement, and reference numbering.

- Double-click text in either pane to locate the corresponding passage in the other.
- Press **⇧⌘Return** for a full compile before submission. If a build fails, the last successful PDF remains visible. The diagnostics panel opens automatically.
- Press **⇧⌘E** to export the last successful build. ArcTeX also saves the preview beside the main source file. If an unrelated `main.pdf` already exists, ArcTeX uses a separate name such as `main-ArcTeX.pdf`.

### Build diagnostics and fixes

Press **⇧⌘D** to review errors, warnings, the compiler log, and up to ten recent failed builds. Select a file and line number to jump to the highlighted source. For common errors, **Preview Fix** shows a local correction before you apply it.

<img src="docs/images/diagnostics-en.png" width="590" alt="A local diagnostic identifies a mismatched figure environment in sections/optics.tex and offers a preview of the correction">

In this example, line 4 opens `\begin{figure}` and line 9 closes `\end{figure*}`. Review the proposed change to `\end{figure}` and confirm it. ArcTeX verifies that the source still matches the diagnostic before making the edit.

## Optional integrations

### Overleaf sync

Open **File → Overleaf Sync…** with **⇧⌘O**. PowerPoint revisions update the local project automatically. Overleaf transfers require review and confirmation.

| Git sync | ZIP import and export |
| --- | --- |
| ![Overleaf connection panel with project URL and Git access token fields](docs/images/overleaf-en.png) | ![Source ZIP review showing the main source, style file, and linked figure PDF](docs/images/sync-en.png) |
| For projects with Git access, enter the Overleaf project URL and Git access token. Select **Connect and Compare**. ArcTeX uses the token for the current session. | **Import ZIP** compares the local project with downloaded sources. **Export ZIP** creates a source archive for manual upload. Both options work without Git access. |

Select a file name to compare versions. In Git mode, choose **Upload**, **Download**, or **Skip** for each file, then select **Review Changes…**. Conflicts are skipped by default. ArcTeX backs up local files before replacing them. The main preview PDF is excluded from sync, while figure PDFs can be shared with the source.

### AI-assisted editing

Open **ArcTeX → AI Settings…** (**⌘,**) to select Codex CLI, Claude Code, or Gemini CLI. Use **Browse…** to locate the executable or **Find & Test** to check a detected installation. **Test Connection** sends a fixed test message without manuscript text. Provider charges may apply.

ArcTeX can use a supported local Codex sign-in through the CLI with read-only access. To sign in separately, turn off **Use existing Codex login** and select **Sign In**. ArcTeX saves the CLI path and model locally. An API key entered here lasts only for the current session.

<details>
<summary>AI connection settings</summary>

<img src="docs/images/ai-settings-en.png" width="640" alt="AI Settings showing the provider, CLI, model, session key and optional automatic diagnostics">

</details>

1. Select a passage and press **⌘K**. With no selection, ArcTeX inserts the accepted response at the cursor.
2. Choose a provider, enter the editing instruction, and press Return.
3. Review the proposed LaTeX. **Apply Suggestion** updates the source. **Discard** keeps the original text. Press **⌘Z** to undo an applied edit.

<img src="docs/images/assistant-en.png" width="620" alt="AI editing panel showing a sample sentence revision with Discard and Apply Suggestion controls">

ArcTeX sends the instruction and selected text to the chosen command-line tool. The provider may process this content remotely. Account usage limits apply.

### Review the context sent for AI diagnostics

AI diagnostics are optional. Select **Review AI Context** on an error card to inspect the project-relative paths and source excerpts. A request can include the error, line number, affected source line, up to three lines on either side, the opening line of the enclosing environment, and up to 14 related paths. Figures and bibliography files are referenced by name. Their contents are excluded.

<img src="docs/images/context-en.png" width="512" alt="The context preview lists the main document, affected source file, related figure and selected lines">

**Automatic AI diagnostics for this project** is off by default. When enabled, the first eligible error can be sent automatically to the selected provider. Keep it off to review each request before sending. Filtering covers common secrets and local paths, but manuscript text can still contain confidential information. Applying a suggested edit always requires confirmation.

## Keyboard shortcuts

| Action | Shortcut |
| --- | --- |
| Create a project / Open a project | ⌘N / ⌘O |
| Toggle the file list / PDF preview | ⌘1 / ⌘2 |
| Find and replace | ⌘F |
| Zoom in / out in the active pane | ⌘+ / ⌘− |
| Reset the editor font size or fit the preview to its width | ⌘0 |
| Insert the current PowerPoint slide | ⇧⌘P |
| Insert an image or presentation from disk | ⇧⌘I |
| Open AI Edit | ⌘K |
| Open AI Settings | ⌘, |
| View diagnostics and build history | ⇧⌘D |
| Open Overleaf Sync | ⇧⌘O |
| Compile / Run a full compile | ⌘Return / ⇧⌘Return |
| Export PDF | ⇧⌘E |

<details>
<summary>Local storage and troubleshooting</summary>

- ArcTeX autosaves source files in the project folder. Preferences, slide links, sync backups, and the editable example are stored in `~/Library/Application Support/ArcTeX/`. ArcTeX and Tectonic use `~/Library/Caches/` for caches.
- Projects can reside on local internal or external disks. Select the project folder directly. ArcTeX rejects symbolic links in project paths.
- If compilation stalls, check the network connection and run `tectonic --version`. ArcTeX searches Homebrew, `~/.cargo/bin`, and `~/.local/bin`. The compilation log lists missing packages.
- If PowerPoint is unavailable, check **System Settings → Privacy & Security → Automation**. Static PDF, PNG, and JPEG figures can be inserted independently. Use **Document → Choose Page from PDF…** to extract a single PDF page.

</details>

<details>
<summary>Testing and packaging</summary>

Run `./test.sh` from the checkout in a macOS desktop session. The suite prepares an isolated TeX cache, exercises the native interface and local Git and ZIP transfers, and checks for at least 80% line coverage. AI responses and PowerPoint interactions use test fixtures. The optional `Tests/Sample.sh` rendering check also requires Poppler.

Run `Tools/package.sh` from a committed Git checkout to build the Mac and source archives from `HEAD`. The archives are written to `Release/`.

</details>

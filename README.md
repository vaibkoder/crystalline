# Crystalline

Develop photos on 19 invented film stocks, with coloured halos, contact sheets, film borders and double exposures. A free, open-source Mac app.

![The Crystalline window: a list of films on the left, controls on the right, and a photo split between the original and the developed version](docs/images/before-after.jpg)

*Drag the handle under the photo to compare before and after. It stays where you leave it. Or press and hold the photo to see the original.*

Crystalline models a piece of film. It fills each layer with light-sensitive grains of different sizes, works out how much light each one catches, develops them, then scans and prints the result. Grain, halation and highlight roll-off come out of that process. No textures or LUTs are laid over your photo.

## What you can do

### Choose from 19 films

They are original designs: colour negative, slide, black and white, and redscale. The contact sheet (⌘K) shows your photo on all of them, or a whole shoot at once. Circle the frames you like and export only those.

![A contact sheet with one photo on all 19 films](docs/images/contact-sheet.jpg)

### Make lights glow in colours real film can't

Bright light bounces off the back of film and leaves a halo, normally red or orange. Crystalline also has films that glow gold, green, blue, violet and cyan.

![A silhouette against a bright sea, with cyan halos on the developed side](docs/images/coloured-halos.jpg)

![The same photo on five films, with red, gold, green, blue and violet halos](docs/images/halo-colours.jpg)

### Soften the lens

Soft lens acts like a diffusion filter in front of the camera. It spreads the light before it reaches the film, so highlights glow and the grain stays crisp.

![A sunset, before and after, with the Soft lens slider at 90%](docs/images/soft-lens.jpg)

![The same sunset with Soft lens off, at 100% and at 200%](docs/images/soft-lens-steps.jpg)

### Keep the film edge, or shrink the film

Print the frame with its edge markings, through the sprocket holes, or in a filed carrier. A smaller film format makes coarser grain.

![Three examples: black and white with a film edge, orange redscale, and a full-size detail showing the grain of small-format film](docs/images/borders-and-grain.jpg)

### And more

- **Files:** iPhone DNG and ProRAW, other RAW formats macOS can decode, HEIC, JPEG, PNG and TIFF
- **Two ways to read a RAW:** Linear RAW, the normal one, gives the film the sensor's own light without Apple's tone curve, sharpening or local contrast. macOS RAW lets Apple finish the photo first and then puts the film on top, like converting it to a TIFF and opening that. It can keep more of a bright sky and open up the shadows, depending on the film and settings. The switch is under Advanced, at the bottom of the controls

  ![The same photo on the same film twice: with Linear RAW the sky on the left is close to white, and with macOS RAW its clouds show](docs/images/raw-modes.jpg)

- **Match a picture:** drop in a picture you like, and Crystalline finds the closest film and adjusts it
- **Double exposures and light leaks,** added as light before development
- **Explained as you go:** rest the pointer on any control to see what it does, and how it differs from similar ones
- **Your own films:** adjust grain, halation, development, colour and paper, then save the result and share it as a small file
- **Export** to JPEG, HEIC, 16-bit PNG or 16-bit TIFF. Exports keep the camera model, date and exposure, and leave out the location unless you switch it on
- **From the command line,** or with an AI choosing the settings (below)

The app works entirely on your Mac and uploads nothing. Only the `auto` command sends anything out.

## Build

Needs an Apple silicon Mac, macOS 14 or later, and Xcode 16 or later. Tested with Xcode 26.

```bash
git clone https://github.com/vaibkoder/crystalline.git
cd crystalline
./scripts/build-app.sh
```

That makes `build/Crystalline.app`. Open it with `open build/Crystalline.app`. Run the tests with `swift test`, which takes a minute or two.

The app is signed for local use only. To give it to other people, set `SIGN_ID` to your Developer ID and notarise the result; otherwise macOS will warn them when they open it.

## Command line

```bash
.build/release/crystalline-cli photo.dng -o print.jpg --stock neon800 --set grainSize=1.5
```

The build script above makes `crystalline-cli` too. `-o` replaces an existing file, but never one of the photos you gave it.

```bash
.build/release/crystalline-cli --sheet photo.dng -o sheet.jpg              # one photo on every film
.build/release/crystalline-cli photo.dng -o print.jpg --match liked.jpg    # borrow a picture's look
.build/release/crystalline-cli photo.dng -o print.jpg --with other.dng --border edge
.build/release/crystalline-cli photo.dng -o print.jpg --soft 1              # soft lens, 0 to 2
.build/release/crystalline-cli photo.dng -o print.jpg --raw macos           # let macOS finish the RAW first
```

`--list` shows the films and papers, and `--help` shows every option. `--settings file.json` loads a full set of adjustments. The other options go on top of it.

## Develop with AI

```bash
.build/release/crystalline-cli auto ~/Pictures/Trip -o ~/Pictures/Prints --look "warm late-90s holiday album, gentle grain"
```

Claude looks at every photo and picks one look for the set. Then it chooses the film, paper, exposure, contrast, white balance, colour and grain for each photo. Crystalline develops small test prints, Claude compares them with the originals and corrects its choices, and Crystalline exports the finished photos. You also get a before-and-after sheet and a `plan.json` with every choice and the reason for it. `auto` never overwrites a file. `plan.json` lists where your photos are, including your Mac user name, so check it before you share it.

![The same photo twice on one film: on its own the sky is blown out to white, and with the AI's settings the sky turns peach and grey with visible clouds, the blues soften and the grain is stronger](docs/images/ai-look.jpg)

*One photo, one film. On its own, the film burns out the sky. With settings chosen by an AI, the clouds come back, the blues fade like an old print, and the grain is stronger and less colourful. The film is a personal one, adapted from Ritchie Roesch's [Pacific Blues](https://fujixweekly.com/2022/12/06/pacific-blues-fujifilm-x-t5-x-trans-v-film-simulation-recipe/) camera recipe, and isn't included.*

- `--look "TEXT"` describes what you want. Without it, Claude uses your taste, or its own judgement.
- `.build/release/crystalline-cli taste "warm skin, never faded blacks"` saves a lasting preference. Adjustments you have made in the app count as well, and films you saved there can be chosen. `--no-taste` ignores all three.
- `--like PICTURE` shows Claude a picture whose look you like. `--film ID` limits the choice of films.
- `--plan-only` stops before exporting. `--reviews 0` skips the check, and up to 3 checks harder.
- `--raw macos` lets macOS finish RAW photos before the film sees them. The plan remembers it.
- `--size`, `--border` and `--as heic` set how the photos are exported.

If [Claude Code](https://code.claude.com) is installed, this uses its `claude` command with the sign-in you already have (`claude auth login`). Claude gets no tools and none of your Claude Code setup. Without Claude Code, or with `--ai api`, it uses `ANTHROPIC_API_KEY`, which is billed to that account. `--model` picks a model. The default for the API, Claude Opus 5.6, needs 30-day data retention.

**What leaves your Mac:**

- Reduced copies of your photos and of any `--like` pictures
- A small piece from the middle of each test print, at full size, for judging grain
- Some brightness measurements, and what you wrote in `--look`
- Unless you add `--no-taste`: your saved taste, the settings of photos you adjusted in the app, and the names and descriptions of films you saved there

File names, locations and other metadata are never sent. Nor are whole photos at full size.

To use another AI agent, or do it by hand:

```bash
.build/release/crystalline-cli look ~/Pictures/Trip -o work              # previews, instructions (brief.md) and a plan.json to fill in
.build/release/crystalline-cli develop work/plan.json -o work --preview  # quick comparisons
.build/release/crystalline-cli develop work/plan.json -o prints          # the finished photos
```

## How it works

| Stage | What happens |
|---|---|
| Lens | With the soft lens on, a small part of the light spreads close by and across the frame. |
| Expose | The RAW is decoded to linear light. With macOS RAW, and with JPEGs and other finished pictures, some of the contrast already in the picture is taken back out first. Each layer's spectral sensitivity decides how much of it that layer sees. |
| Halation | Light crosses the clear base and reflects off the back. Fresnel reflection sets how much returns and where, which gives the ring its size. |
| Chemistry | Developing one area holds back its neighbours and the other layers. This makes colours purer and edges crisper. |
| Crystals | Crystals are drawn per square micron with a Poisson count. One that catches four or more photons develops. Fast and slow crystals together give the film its latitude. |
| Scan | Each pixel averages the light passing through the film beneath it. |
| Print | The negative is inverted through a paper curve balanced so grey stays grey. |

Crystals are generated from their position on the film, so nothing is stored and the pieces the frame is developed in join without seams. A 12 MP frame of 35mm film holds roughly 2.5 to 35 billion crystals, depending on the stock. On an M4 Pro that takes about 1 to 14 seconds when nothing else is using the GPU.

Film passes slightly more light than its average density suggests, because light leaks between dye clouds. Crystalline allows for that (Campbell's theorem for a Poisson process), so the live proof closely matches the finished frame. Very grainy films finish a little brighter than their proof: up to about a tenth of a stop overall, and more in the shadows.

The main files are `Kernels.swift` (GPU code), `Emulsion.swift` (film model), `FilmStock.swift` (the stocks), `Engine.swift`, `FilmFrame.swift` (borders), `LookMatch.swift` (matching), and `Recipe.swift` and `Printer.swift` (AI).

## What it isn't

The stocks are original designs tuned by eye. They are not measurements of real products. The model is simplified: crystals are flat, the layers don't shade each other, and development is a single step. Matching a picture copies its general colour, tone and grain. It can't recover the exact film.

## Credits

The idea of simulating film crystal by crystal came from [AaronFilm](https://www.aanalog.co/products/#aaronfilm) by Aanalog. Crystalline is an independent project with its own code, film designs and interface. It is not affiliated with, sponsored by or endorsed by Aanalog. Product names belong to their owners.

## Licence

The code is under the [MIT licence](LICENSE). The sample photos in `docs/images` belong to the author and are not covered by it. Please don't reuse them.

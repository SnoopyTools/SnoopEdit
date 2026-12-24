# SnoopEdit

A multi-track video editor for iPhone, in SnoopVideo's editing-suite style. Every edit is made by hand; AI only does one thing, making new media, behind the CREATE button.

- **Timeline**: main track plus unlimited layers, text and audio tracks. Split, trim with snapping, cut left/right of the playhead, long-press to move, pinch to zoom, markers, undo and redo. Layers follow the clip they sit over.
- **Frames**: copy the finished frame or the untouched original, save as PNG, HEIF or JPEG, freeze, or drop it back in as a layer. Frame stepping and a jog wheel.
- **Captions**: tap along to a script, import/export SRT (VTT import), word-by-word styles, presets, imported fonts.
- **Colour**: looks, .cube LUTs, full sliders, three-way wheels, tone curve, live scopes, adjustment layers.
- **Layers**: picture-in-picture, green screen, masks, 15 blend modes, 21 effects, 18 transitions, keyframes on position, size, rotation, opacity and volume.
- **Speed**: 1/16× to 16×, speed ramps, reverse.
- **Audio**: waveforms, voiceover, mixer with 3-band EQ, low cut, noise gate, compressor and ducking, volume up to 200%.
- **Export**: up to 4K60 in H.264, HEVC or ProRes (on iPhones that support it).
- **AI Create**: images free with no key (one every 45 seconds). Video, music, sound effects and voices use your own [Pollinations](https://enter.pollinations.ai) key. Only the prompt is sent.

Projects are in Files › On My iPhone › SnoopEdit › Projects.

## Build
GitHub Actions tests the editing core, builds an unsigned `SnoopEdit.ipa`, runs a self-test in the iPhone simulator and publishes builds of `main` to Releases. Install with LiveContainer, Sideloadly or AltStore.

Local: `brew install xcodegen && xcodegen generate && open SnoopEdit.xcodeproj`

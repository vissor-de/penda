# 10 Apple Intelligence

Apple Intelligence is used only where it makes creating better, never as decoration. Everything runs on device. Penda must work fully on Macs without Apple Intelligence; these features simply hide there.

The main tool is Apple's Foundation Models framework (the on-device language model, macOS 26 and newer), with guided generation so the model returns structured data the app can trust.

## Ideas, by tier

### Next

**Mood to scene**
- Type or say a mood: "rainy evening in a harbour", "calm morning tea".
- The model returns a structured scene: material, 4 ink types and colours, liquid behaviour tweaks (within safe ranges), and a suggested first gesture.
- The user sees it applied instantly and can keep, adjust or undo.

**Artwork titles**
- Suggests a short title from the material, colours and a description of the result. One tap to accept.

**Daily prompt**
- Generates a small daily challenge: a material, a palette and one line of encouragement.

### After v1

**Describe my artwork**
- An accessible description of the piece for VoiceOver and for alt text when sharing.

**Palette from a photo**
- Pick a photo; Vision and the model extract a 4-ink palette that suits the material.

**Voice control while creating with hands**
- "Switch to honey", "slow motion", "new ink, deep red", so hands never leave the creation.

**Guided learning**
- Short, contextual tips based on what the user is doing ("try a slower stir in honey").

## Not using

- Image generation. Penda's art comes from the simulation and the person, never from a generator. This is part of the brand promise.

## Technical notes

- Check model availability at runtime and hide features when unavailable.
- Use guided generation with Swift types for scene data, then clamp every value to the material's safe ranges before applying.
- Keep prompts and outputs on device. No network calls.

# `<talking-avatar>`: speaking character for bots

One file, no dependencies. Drop it into any web page or chatbot UI. It lip-syncs (15 mouth shapes) and moves its eyebrows, blinks and head while your bot talks.

```
talking-avatar/
├─ talking-avatar.js      ← the component (character built in, ~325 KB)
├─ character-aya.json     ← the same character as data (for setCharacter)
├─ demo.html              ← streaming chat-bot demo
└─ README.md
```

Open `demo.html` through a local server (`npx serve .` or VS Code Live Server). Don't open it as a `file://` path.

---

## 1. Add it to a page

```html
<script src="talking-avatar.js"></script>
<talking-avatar id="ava" crop="bust"></talking-avatar>
```

Size it with CSS (`talking-avatar { width: 320px }`). Its height follows the crop automatically.

| Attribute | Values | Default |
|---|---|---|
| `crop` | `full` (whole photo), `bust` (head and shoulders), `face`, or `x,y,w,h` in source pixels (900×1600) | `full` |
| `motion` | `on` / `off`: head sway, nods, tilts | `on` |
| `rate` / `pitch` | browser-voice speed and pitch | `1` / `1.1` |
| `voice` | part of a voice name, e.g. `Samantha`, `Google UK English Female` | auto |
| `lang` | `en`, `ml`, `hi` … picks a voice for that language | from the text |
| `muted` | present = animate only, no browser voice | off |

CSS variable `--ta-bg` sets the background colour (default black).

**Browsers block sound until the user clicks.** Call `ava.unlock()` once inside your Send button or mic button handler.

---

## 2. Pick the path that matches your bot

### A. Text-streaming bot (LLM → browser voice)
The avatar speaks with the browser's built-in voice. Text is spoken sentence by sentence while it is still streaming.

```js
sendBtn.onclick = async () => {
  ava.unlock();
  ava.stop();                       // barge-in: cut off the previous answer
  ava.setState('thinking');
  const res = await fetch('/api/chat', { method: 'POST', body: JSON.stringify({ q }) });
  const reader = res.body.pipeThrough(new TextDecoderStream()).getReader();
  for (;;) {
    const { value, done } = await reader.read();
    if (done) break;
    ava.pushText(value);            // token or chunk, any size
  }
  ava.flush();                      // speak whatever is left
};
```
Markdown, links, code blocks and emoji are stripped before speaking. For a single finished answer, `await ava.speak(text)` works too.

### B. Streaming TTS audio (ElevenLabs, OpenAI, Azure, Google …)
Feed raw PCM chunks as they arrive. The avatar plays them gap-free and lip-syncs from the sound.

```js
// ElevenLabs WebSocket (output_format=pcm_24000). It also sends timing!
ws.onmessage = e => {
  const m = JSON.parse(e.data);
  if (m.audio) ava.pushAudio(m.audio, { sampleRate: 24000, alignment: m.alignment });
};
```
```js
// OpenAI Realtime: response.audio.delta events (PCM16, 24 kHz, base64)
if (ev.type === 'response.audio.delta') ava.pushAudio(ev.delta, { sampleRate: 24000 });
```
`chunk` can be an ArrayBuffer, Uint8Array, Int16Array, Float32Array or base64 string. Options are `{ sampleRate, format: 'pcm16' | 'float32', alignment }`. Request **PCM**, not MP3, from your TTS service for this path.

When `alignment` is passed, the mouth follows the exact word timing (best quality). Without it, the mouth follows loudness and pitch, which works for any voice.

Supported alignment formats:
- ElevenLabs: `{ chars, charStartTimesMs, charsDurationsMs }` (WebSocket) or `{ characters, character_start_times_seconds, character_end_times_seconds }` (with-timestamps REST)
- Generic word list: `[{ word, start, end }]` in seconds (Whisper / Deepgram / Azure word timings)

### C. Whole audio file or URL
```js
await ava.playAudio(blobOrUrlOrArrayBuffer, { alignment });   // resolves when finished
ava.playAudio(document.querySelector('audio'));              // your own <audio> element
```

### D. Live voice call (WebRTC, Vapi, Retell, LiveKit, OpenAI Realtime over WebRTC)
```js
pc.ontrack = e => {
  audioEl.srcObject = e.streams[0];      // you play it
  ava.attachStream(e.streams[0]);        // avatar watches it and moves its lips
};
// later
ava.detachStream();
```

---

## 3. Bot states and expressions

```js
ava.setState('listening');   // user is talking: attentive head tilt, small nods
ava.setState('thinking');    // waiting for the LLM: brows pulled in, head tilted
ava.setState('idle');        // speaking is set automatically
```

Manual controls:
```js
ava.express('raised' | 'surprise' | 'concern' | 'thinking', ms)
ava.smile(ms)      ava.blink()      ava.nod(strength 0..1)      ava.tilt(deg, ms)
ava.setViseme('Ah')  // force a mouth shape (AE Ah BMP ChJ EE Er FV Ih KGHNG Oh R SZ TLDN Th WOO, or null)
ava.stop()           // stop everything now
```

Expressions are also automatic from the words: questions → raised brows and a tilt; key words or "!" → raised brows and a nod; "sorry / problem / difficult" → concerned brows; "think / how / why / idea" → thinking brows; "hello / great / thanks" → smiling eyes.

## 4. Events
```js
ava.addEventListener('speechstart', e => {});   // e.detail.mode: tts | pcm | audio | stream
ava.addEventListener('speechend',   e => {});   // e.detail.interrupted on stop()
ava.addEventListener('word',        e => {});   // e.detail.word: highlight captions
ava.addEventListener('viseme',      e => {});
ava.addEventListener('statechange', e => {});
```
Properties: `ava.speaking`, `ava.state`, `ava.voices`.

## 5. Frameworks
- **React:** `<talking-avatar ref={ref} crop="bust" />`, then `ref.current.pushText(...)`. Load the script once in `index.html` or with `import './talking-avatar.js'`.
- **Vue / Svelte / Angular:** use it as a normal custom element (Angular: add `CUSTOM_ELEMENTS_SCHEMA`).
- **Flutter / React Native:** host `demo.html`-style page in a WebView and call `ava.pushText()` via `evaluateJavascript` / `injectJavaScript`.

## 6. Another character
`ava.setCharacter(json)` swaps the face. The JSON format is in `character-aya.json`: a base image, 15 mouth frames with their box, and optional brow and eye layers.

## Notes
- Browser voices differ by device. Voices installed on the device (Samantha on Mac, Microsoft voices on Windows) give exact word timing. Some online voices don't, so the avatar estimates the timing.
- For the most natural result in production, use path B with a TTS service that returns alignment (ElevenLabs).
- Malayalam text is mapped to mouth shapes too. Speaking it needs a Malayalam voice on the device, or path B.

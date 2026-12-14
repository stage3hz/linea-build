# INVIZENT / PULSE — initial product direction

This experimental branch descends from the existing performance branch, which itself descends from next.
No production deployment, signing keys or account migrations.

## Design contract
- Communication is obvious at any age. Use plain Russian action labels and standard accessibility semantics.
- A premium graphite/silver surface, purposeful light, clear content. No decorative timer or continuous animation for connection state.
- A visible More entry rather than requiring a hidden gesture. Keep the original gestures as optional shortcuts.
- Direct call and tap-to-record alternatives in chat. Recording preview, cancel and send are distinct.
- Never show delivery before acknowledgement or claim the network is available just because an interface is up.
- No weaker encryption, automatic trust or unauthenticated routing. Preserve the existing server and device-proof policy.
- Respect larger system text and reduced motion; the first version improves specific controls, not the whole app's accessibility.

## Acceptance / not yet proven
- iOS and Android build, test; test control geometry and VoiceOver / TalkBack on real devices.
- Check normal, slow, lost and returning networks; cold start and Wi-Fi/cellular transitions with live calls.
- Measure time-to-first-cached-chat, tap-to-local-message, network delivery acknowledgement, call setup, recording readiness separately.
- Test secure durable outbox before encryption, interrupted media upload, duplicate suppression, app restart, and recovery. Existing outbox only covers what has already been encrypted.
- No claim of 120 FPS, battery improvement, universal connectivity, accessibility certification or industry-first invention until measured.

## Next steps
Priority for foreground conversation and call signals over inbox catch-up, durable local-first composition, explicit delivery state, a short record flow with real permission/camera tests, consistent accessible Android controls, and a separately reviewed redesign of chat lists, profiles and onboarding.

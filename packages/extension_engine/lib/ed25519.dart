/// Ed25519 alone, for code that must not load the script engine (release tools).
library;

export 'src/ed25519.dart' show ed25519PublicKey, ed25519Sign, ed25519Verify;

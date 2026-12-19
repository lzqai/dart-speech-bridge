# Contributing

Use synthetic fixtures and injected HTTP clients. Keep unit tests deterministic, offline and independent of provider accounts. Reproduce defects with a failing test and include the expected result.

```sh
dart pub get --enforce-lockfile
dart format lib test example
dart analyze --fatal-infos
dart test --reporter expanded
dart run example/quick_start.dart
```

Before changing a provider, exercise success, malformed responses, transport failures and the metadata sent on the wire. When changing public behavior, update both READMEs and the changelog. Never attach real recordings, transcripts, credentials or provider responses.

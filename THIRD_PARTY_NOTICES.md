# Third-party sources

`third_party/keyword-transformer` contains an unmodified runtime subset and the original KWT-1 checkpoint/configuration from [ARM-software/keyword-transformer](https://github.com/ARM-software/keyword-transformer), commit `237e4097afd4f6851e0b82f0a8d65c2dfe8eae30`. Its Apache-2.0 license is retained as `third_party/keyword-transformer/LICENSE.txt`. The exact selected files and their SHA-256 hashes are recorded in `software/upstream_snapshot.json`.

`tests/fixtures/audio` contains 44 real WAV files from Google Speech Commands V2 (four additional smoke entries are generated silence). Speech Commands is distributed under CC BY 4.0. Its license and source README, including attribution details, are retained in `tests/fixtures/LICENSE` and `tests/fixtures/SOURCE_README.md`. Each selected file and its PCM hash are identified by `software/artifacts/manifests/smoke.jsonl`.

The full Speech Commands archive is external to Git. Its original download URL, size and SHA-256 are fixed in `provenance/dataset_archive.json`. No Git credential or authentication token is part of this repository.

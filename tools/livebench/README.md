# livebench

Listen, offline: songs back to back through the live core (`bk::LiveAnalyzer`, 0.5 s chunks), gaps 0 / 1.5 / 3.5 / 5 s repeating, scored for missed song changes, false splits, and readings right after 30 s.

Run: `sh tools/livebench/run.sh <songs.tsv> <work folder on J2023> <name>`. `songs.tsv` is one song per line, tab-separated: `id`, audio path, BPM, key (`E minor`). `prep.py` decodes each song once to `<work>/pcm/<id>.f32` (first 150 s, mono, 44.1 kHz, the repo's ffmpeg); `livebench` writes `<work>/<name>.jsonl`; `score.py <songs.tsv> <run.jsonl>...` scores runs side by side. Audio and PCM never go in the repo.

The A-059 / A-040 set (34 songs, 17 changes under 3 s of gap): `songs-a059.tsv` holds its 30 beats from `docs/research/pt-ground-truth/labels.csv` (audio11k, paths from the main checkout); append its last 4 rows, J's KDTHISDATWAVE WAVs on his Desktop, in this order: `kd103` 96.0 B major, `kd108` 96.0 D minor, `kd105` 99.0 E minor, `kd107` 105.0 E minor.

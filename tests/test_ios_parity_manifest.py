from scripts.ios_parity_manifest import MANIFEST, build_manifest


def test_ios_parity_manifest_matches_current_python_parsers():
    import json

    assert json.loads(MANIFEST.read_text(encoding="utf-8")) == build_manifest()

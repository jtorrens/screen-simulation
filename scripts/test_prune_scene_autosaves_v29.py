#!/usr/bin/env python3

import json
import tempfile
import unittest
import uuid
from pathlib import Path

from prune_scene_autosaves_v29 import ValidationError, analyze, apply


def snapshot(duration, frame=0, zoom=1):
    return {
        "schema": "ScreenSimulation.SavedScene.v30",
        "source": {"kind": "syntheticPattern", "patternRawValue": 1, "assets": []},
        "currentFrame": frame,
        "durationFrames": duration,
        "viewerZoom": zoom,
        "viewerPanX": 0,
        "viewerPanY": 0,
        "viewerIsFitted": True,
        "authoring": {"schema": "ScreenSimulation.SceneAuthoring.v6"},
        "generatedEnvironment": None,
        "tracking": None,
        "fusionTrackerMotion": None,
        "trackingSceneMethod": "fusionComposition",
        "animation": {"schema": "ScreenSimulation.SceneAnimation.v2", "scalarTracks": [], "transformTracks": []},
    }


def revision(scene_dir: Path, scene_id: uuid.UUID, saved_at: float, duration, frame=0, zoom=1):
    revision_id = uuid.uuid4()
    stem = str(revision_id)
    document = {
        "schema": "ScreenSimulation.SceneAutosave.v7",
        "id": str(revision_id).upper(),
        "originalSceneID": str(scene_id).upper(),
        "sceneName": "Escena",
        "savedAt": saved_at,
        "snapshot": snapshot(duration, frame, zoom),
        "thumbnailFileName": f"{stem}.png",
    }
    (scene_dir / f"{stem}.json").write_text(json.dumps(document), encoding="utf-8")
    (scene_dir / f"{stem}.png").write_bytes(bytes([int(saved_at)]))
    return stem


class PruneSceneAutosavesTests(unittest.TestCase):
    def test_retains_newest_occurrence_of_three_distinct_states_and_backups_source(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary) / "Autosave.v29"
            scene_id = uuid.uuid4()
            scene_dir = root / str(scene_id)
            scene_dir.mkdir(parents=True)
            revision(scene_dir, scene_id, 1, None)
            revision(scene_dir, scene_id, 2, 10)
            revision(scene_dir, scene_id, 3, 20)
            revision(scene_dir, scene_id, 4, 30)
            newest_b = revision(scene_dir, scene_id, 5, 10, frame=19, zoom=2)

            plan = analyze(root)
            self.assertEqual(len(plan.revisions), 5)
            self.assertEqual(len(plan.retained), 3)
            self.assertEqual(plan.retained[0].revision_id, newest_b)

            final, backup = apply(plan)
            self.assertEqual(len(final.revisions), 3)
            self.assertEqual(len(analyze(backup).revisions), 5)
            self.assertEqual(len(list(root.rglob("*.*"))), 6)

    def test_unknown_file_blocks_cleanup_without_mutation(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary) / "Autosave.v29"
            scene_id = uuid.uuid4()
            scene_dir = root / str(scene_id)
            scene_dir.mkdir(parents=True)
            revision(scene_dir, scene_id, 1, None)
            unexpected = scene_dir / "ambiguous.bin"
            unexpected.write_bytes(b"do not delete")

            with self.assertRaises(ValidationError):
                analyze(root)
            self.assertEqual(unexpected.read_bytes(), b"do not delete")


if __name__ == "__main__":
    unittest.main()

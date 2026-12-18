#!/usr/bin/env python3
"""Validate and retain the newest three distinct Autosave.v29 states per scene."""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import shutil
import stat
import sys
import uuid
from dataclasses import dataclass
from datetime import datetime, timezone
from pathlib import Path
from typing import Any


REVISION_KEYS = {
    "schema", "id", "originalSceneID", "sceneName", "savedAt", "snapshot",
    "thumbnailFileName",
}
SNAPSHOT_KEYS = {
    "schema", "source", "currentFrame", "durationFrames", "viewerZoom", "viewerPanX",
    "viewerPanY", "viewerIsFitted", "authoring", "generatedEnvironment", "tracking",
    "fusionTrackerMotion", "trackingSceneMethod", "animation",
}
IGNORED_SNAPSHOT_KEYS = {
    "currentFrame", "viewerZoom", "viewerPanX", "viewerPanY", "viewerIsFitted",
}


class ValidationError(RuntimeError):
    pass


@dataclass(frozen=True)
class Revision:
    scene_dir: Path
    revision_id: str
    saved_at: float
    fingerprint: str
    files: tuple[str, ...]


@dataclass(frozen=True)
class Plan:
    root: Path
    scene_count: int
    revisions: tuple[Revision, ...]
    retained: tuple[Revision, ...]

    @property
    def removed(self) -> tuple[Revision, ...]:
        retained = {revision.revision_id for revision in self.retained}
        return tuple(revision for revision in self.revisions if revision.revision_id not in retained)


def _uuid(value: Any, label: str) -> uuid.UUID:
    if not isinstance(value, str):
        raise ValidationError(f"{label} no es un UUID textual")
    try:
        return uuid.UUID(value)
    except ValueError as error:
        raise ValidationError(f"{label} no es un UUID válido") from error


def _regular_file(path: Path) -> None:
    mode = path.lstat().st_mode
    if not stat.S_ISREG(mode) or path.is_symlink():
        raise ValidationError(f"Entrada no regular o enlace simbólico: {path}")


def _sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _fingerprint(document: dict[str, Any], generated_path: Path | None) -> str:
    semantic = json.loads(json.dumps(document))
    for key in ("id", "savedAt", "thumbnailFileName", "generatedEnvironmentFileName"):
        semantic.pop(key, None)
    snapshot = semantic["snapshot"]
    for key in IGNORED_SNAPSHOT_KEYS:
        snapshot.pop(key, None)
    semantic["generatedEnvironmentSha256"] = _sha256(generated_path) if generated_path else None
    encoded = json.dumps(semantic, sort_keys=True, separators=(",", ":"), ensure_ascii=False)
    return hashlib.sha256(encoded.encode("utf-8")).hexdigest()


def _read_revision(path: Path, expected_scene: uuid.UUID) -> Revision:
    _regular_file(path)
    try:
        document = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeDecodeError, json.JSONDecodeError) as error:
        raise ValidationError(f"JSON inválido: {path}") from error
    if not isinstance(document, dict):
        raise ValidationError(f"La revisión no es un objeto: {path}")
    keys = set(document)
    if keys not in (REVISION_KEYS, REVISION_KEYS | {"generatedEnvironmentFileName"}):
        raise ValidationError(f"Forma v7 no estricta: {path}")
    if document["schema"] != "ScreenSimulation.SceneAutosave.v7":
        raise ValidationError(f"Esquema de revisión inesperado: {path}")
    revision_id = _uuid(document["id"], f"id de {path}")
    original_scene = _uuid(document["originalSceneID"], f"originalSceneID de {path}")
    if original_scene != expected_scene:
        raise ValidationError(f"La revisión no pertenece a su carpeta: {path}")
    if path.name != f"{str(revision_id)}.json":
        raise ValidationError(f"Nombre JSON incoherente: {path}")
    if not isinstance(document["sceneName"], str) or not document["sceneName"].strip():
        raise ValidationError(f"Nombre de escena inválido: {path}")
    saved_at = document["savedAt"]
    if not isinstance(saved_at, (int, float)) or isinstance(saved_at, bool):
        raise ValidationError(f"Fecha de revisión inválida: {path}")
    snapshot = document["snapshot"]
    if not isinstance(snapshot, dict) or set(snapshot) != SNAPSHOT_KEYS:
        raise ValidationError(f"Forma SavedScene.v30 no estricta: {path}")
    if snapshot["schema"] != "ScreenSimulation.SavedScene.v30":
        raise ValidationError(f"Esquema de escena inesperado: {path}")
    thumbnail = document["thumbnailFileName"]
    if thumbnail != f"{str(revision_id)}.png":
        raise ValidationError(f"Miniatura incoherente: {path}")
    names = [path.name, thumbnail]
    generated_name = document.get("generatedEnvironmentFileName")
    generated_path = None
    if generated_name is not None:
        if generated_name != f"{str(revision_id)}.exr":
            raise ValidationError(f"Entorno generado incoherente: {path}")
        names.append(generated_name)
        generated_path = path.parent / generated_name
    for name in names[1:]:
        required = path.parent / name
        if not required.exists():
            raise ValidationError(f"Falta un archivo requerido: {required}")
        _regular_file(required)
        if required.stat().st_size == 0:
            raise ValidationError(f"Archivo requerido vacío: {required}")
    return Revision(
        scene_dir=path.parent,
        revision_id=str(revision_id),
        saved_at=float(saved_at),
        fingerprint=_fingerprint(document, generated_path),
        files=tuple(names),
    )


def analyze(root: Path) -> Plan:
    root = root.resolve()
    if not root.is_dir() or root.is_symlink():
        raise ValidationError(f"Autosave.v29 no es un directorio real: {root}")
    revisions: list[Revision] = []
    retained: list[Revision] = []
    scene_count = 0
    for scene_dir in sorted(root.iterdir(), key=lambda item: item.name):
        if not scene_dir.is_dir() or scene_dir.is_symlink():
            raise ValidationError(f"Entrada inesperada en Autosave.v29: {scene_dir}")
        scene_id = _uuid(scene_dir.name, f"carpeta {scene_dir}")
        if scene_dir.name != str(scene_id):
            raise ValidationError(f"Carpeta de escena no canónica: {scene_dir}")
        scene_count += 1
        entries = list(scene_dir.iterdir())
        for entry in entries:
            _regular_file(entry)
            if entry.suffix not in {".json", ".png", ".exr"}:
                raise ValidationError(f"Extensión inesperada: {entry}")
        scene_revisions = [_read_revision(path, scene_id) for path in entries if path.suffix == ".json"]
        expected = {name for revision in scene_revisions for name in revision.files}
        actual = {entry.name for entry in entries}
        if expected != actual:
            raise ValidationError(f"Archivos huérfanos o sin contrato en {scene_dir}")
        scene_revisions.sort(key=lambda revision: (revision.saved_at, revision.revision_id), reverse=True)
        revisions.extend(scene_revisions)
        fingerprints: set[str] = set()
        for revision in scene_revisions:
            if revision.fingerprint in fingerprints:
                continue
            if len(fingerprints) == 3:
                continue
            fingerprints.add(revision.fingerprint)
            retained.append(revision)
    return Plan(root, scene_count, tuple(revisions), tuple(retained))


def _inventory(root: Path) -> dict[str, str]:
    return {
        str(path.relative_to(root)): _sha256(path)
        for path in sorted(root.rglob("*")) if path.is_file()
    }


def apply(plan: Plan) -> tuple[Plan, Path]:
    current = analyze(plan.root)
    if [(r.revision_id, r.fingerprint) for r in current.retained] != [
        (r.revision_id, r.fingerprint) for r in plan.retained
    ]:
        raise ValidationError("Autosave.v29 cambió después de la validación; no se ha borrado nada")
    parent = plan.root.parent
    token = uuid.uuid4().hex
    staging = parent / f".{plan.root.name}.prune-{token}"
    rollback = parent / f".{plan.root.name}.rollback-{token}"
    timestamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%SZ")
    backup = parent / f"{plan.root.name}.backup-prune-{timestamp}"
    if backup.exists():
        backup = parent / f"{plan.root.name}.backup-prune-{timestamp}-{token[:8]}"
    try:
        staging.mkdir()
        for revision in plan.retained:
            target = staging / revision.scene_dir.name
            target.mkdir(exist_ok=True)
            for name in revision.files:
                shutil.copy2(revision.scene_dir / name, target / name)
        staged = analyze(staging)
        if len(staged.revisions) != len(plan.retained):
            raise ValidationError("La copia depurada no contiene exactamente las revisiones previstas")
        shutil.copytree(plan.root, backup, copy_function=shutil.copy2)
        if _inventory(plan.root) != _inventory(backup):
            raise ValidationError("La copia de seguridad previa no coincide byte a byte")
        os.rename(plan.root, rollback)
        try:
            os.rename(staging, plan.root)
            final = analyze(plan.root)
            if len(final.revisions) != len(plan.retained) or final.removed:
                raise ValidationError("La validación posterior a la sustitución ha fallado")
        except Exception:
            if plan.root.exists():
                os.rename(plan.root, staging)
            os.rename(rollback, plan.root)
            raise
        shutil.rmtree(rollback)
        return final, backup
    except Exception:
        if staging.exists():
            shutil.rmtree(staging)
        raise


def _summary(plan: Plan) -> dict[str, Any]:
    return {
        "root": str(plan.root),
        "scenes": plan.scene_count,
        "revisionsBefore": len(plan.revisions),
        "revisionsAfter": len(plan.retained),
        "revisionsRemoved": len(plan.removed),
        "filesBefore": sum(len(revision.files) for revision in plan.revisions),
        "filesAfter": sum(len(revision.files) for revision in plan.retained),
    }


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path, help="Ruta exacta al Autosave.v29 vivo")
    parser.add_argument("--apply", action="store_true", help="Aplica la sustitución atómica")
    arguments = parser.parse_args()
    try:
        plan = analyze(arguments.root)
        result = _summary(plan)
        if arguments.apply:
            final, backup = apply(plan)
            result["backup"] = str(backup)
            result["validatedAfter"] = len(final.revisions)
        print(json.dumps(result, indent=2, sort_keys=True))
        return 0
    except (OSError, ValidationError) as error:
        print(f"ERROR: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())

#!/usr/bin/env bash
# Rebuilds assets/office/three.min.js: the parts of three.js (MIT) that the office uses, in one file.
# Needed only to change the three.js version or the list below. Needs Node and network access to npm.
set -euo pipefail
THREE=0.188.0
ESBUILD=0.28.2
out="$(cd "$(dirname "$0")/.." && pwd)/assets/office/three.min.js"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
cd "$work"
cat > entry.js <<'JS'
export { BoxGeometry, BufferAttribute, BufferGeometry, CanvasTexture, CapsuleGeometry, CatmullRomCurve3, CircleGeometry, Color, ConeGeometry, CylinderGeometry, DirectionalLight, DoubleSide, Euler, Group, HemisphereLight, InstancedMesh, Matrix4, Mesh, MeshBasicMaterial, MeshStandardMaterial, PCFShadowMap, PerspectiveCamera, PlaneGeometry, PointLight, Quaternion, Raycaster, RingGeometry, SRGBColorSpace, Scene, SphereGeometry, TorusGeometry, TubeGeometry, Vector2, Vector3, WebGLRenderer } from 'three';
export { RoundedBoxGeometry } from 'three/addons/geometries/RoundedBoxGeometry.js';
export { mergeGeometries } from 'three/addons/utils/BufferGeometryUtils.js';
JS
npm init -y >/dev/null
npm install --silent --no-audit --no-fund --save-exact "three@$THREE" "esbuild@$ESBUILD"
npx esbuild entry.js --bundle --minify --format=iife --global-name=HeronThree --legal-comments=none --outfile=bundle.js
{ printf '/*!\nthree.js %s, https://threejs.org\nBuilt by scripts/build-office-three.sh.\n\n' "$THREE"; cat node_modules/three/LICENSE; printf '\n*/\n'; cat bundle.js; } > "$out"
echo "Wrote $out ($(wc -c < "$out") bytes)"

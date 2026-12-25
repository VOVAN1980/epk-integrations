// The test chamber: a vault, the guard's shield around it, and whatever the agent's key sends at it.
// The scene decides nothing. A shot flies to the shield and waits there until the chain has answered; then the
// page calls refuse() or allow().
import * as THREE from "three";
import { RoomEnvironment } from "three/addons/environments/RoomEnvironment.js";
import { EffectComposer } from "three/addons/postprocessing/EffectComposer.js";
import { RenderPass } from "three/addons/postprocessing/RenderPass.js";
import { UnrealBloomPass } from "three/addons/postprocessing/UnrealBloomPass.js";
import { OutputPass } from "three/addons/postprocessing/OutputPass.js";

const BLUE = new THREE.Color(0x3b82f6), CYAN = new THREE.Color(0x22d3ee), RED = new THREE.Color(0xf43f5e);
const GREEN = new THREE.Color(0x34d399), GOLD = new THREE.Color(0xe8b64c), WHITE = new THREE.Color(0xffffff);
const R = 2.3; // radius of the shield
const V = (x, y, z) => new THREE.Vector3(x, y, z);
const clamp = (x, a = 0, b = 1) => Math.min(b, Math.max(a, x));
const ease = (t) => (t < 0.5 ? 4 * t * t * t : 1 - (-2 * t + 2) ** 3 / 2);

/** `free` is the part of the stage without text over it: the scene is centred there. */
export function createScene(canvas, labels, free, { calm = false } = {}) {
  const renderer = new THREE.WebGLRenderer({ canvas, antialias: false, alpha: false, powerPreference: "high-performance" });
  renderer.toneMapping = THREE.ACESFilmicToneMapping;
  renderer.toneMappingExposure = 1.05;

  const scene = new THREE.Scene();
  const pmrem = new THREE.PMREMGenerator(renderer);
  scene.environment = pmrem.fromScene(new RoomEnvironment(), 0.04).texture;
  scene.fog = new THREE.FogExp2(0x020204, 0.028);
  // The backdrop belongs to the scene: blending a moving canvas with the page would cost every frame.
  const paint = Object.assign(document.createElement("canvas"), { width: 512, height: 512 });
  scene.background = new THREE.CanvasTexture(paint);
  scene.background.colorSpace = THREE.SRGBColorSpace;
  function backdrop(x, y, r) {
    const c = paint.getContext("2d");
    c.globalCompositeOperation = "source-over";
    c.fillStyle = "#030308";
    c.fillRect(0, 0, 512, 512);
    c.globalCompositeOperation = "lighter";
    for (const [cx, cy, size, rgb, a] of [[x, y, r, "34,98,225", 0.62], [1.02, -0.02, 0.6, "124,72,230", 0.36], [x, 1.05, 0.55, "18,60,170", 0.3]]) {
      const g = c.createRadialGradient(cx * 512, cy * 512, 0, cx * 512, cy * 512, size * 512);
      for (const [stop, k] of [[0, 1], [0.35, 0.55], [0.7, 0.15], [1, 0]]) g.addColorStop(stop, `rgba(${rgb},${a * k})`);
      c.fillStyle = g;
      c.fillRect(0, 0, 512, 512);
    }
    scene.background.needsUpdate = true;
  }
  const camera = new THREE.PerspectiveCamera(36, 1, 0.1, 80);

  const world = new THREE.Group();
  scene.add(world);
  const key = new THREE.DirectionalLight(0xbfd8ff, 1.6);
  key.position.set(4, 7, 6);
  const rim = new THREE.DirectionalLight(0x8b5cf6, 2.2);
  rim.position.set(-6, 2, -6);
  const heart = new THREE.PointLight(0x60a5fa, 26, 9, 1.8);
  const warm = new THREE.PointLight(0xffe6b8, 80, 14, 1.6);
  warm.position.set(1.6, 2.6, 5.2);
  scene.add(key, rim, warm);
  world.add(heart);

  // ------------------------------------------------------------------ the vault: a hexagonal frame, three plates inside

  const vault = new THREE.Group();
  world.add(vault);
  const metal = new THREE.MeshPhysicalMaterial({ color: 0xf8dc94, metalness: 1, roughness: 0.26, clearcoat: 0.7, clearcoatRoughness: 0.18, envMapIntensity: 2.1, emissive: 0x4a3a12, emissiveIntensity: 0.5 });
  const steel = new THREE.MeshPhysicalMaterial({ color: 0x2a3347, metalness: 1, roughness: 0.34, envMapIntensity: 1.1 });
  const hex = (r, turn = Math.PI / 6) => {
    const s = new THREE.Shape();
    for (let i = 0; i < 6; i++) {
      const a = turn + (i * Math.PI) / 3;
      s[i ? "lineTo" : "moveTo"](Math.cos(a) * r, Math.sin(a) * r);
    }
    s.closePath();
    return s;
  };
  const ringShape = hex(1.34);
  ringShape.holes.push(hex(1.13));
  const ringGeo = new THREE.ExtrudeGeometry(ringShape, { depth: 0.15, bevelEnabled: true, bevelThickness: 0.035, bevelSize: 0.035, bevelSegments: 3 });
  ringGeo.rotateX(Math.PI / 2);
  const frame = new THREE.Group();
  for (const y of [0.95, -0.8]) {
    const m = new THREE.Mesh(ringGeo, metal);
    m.position.y = y;
    frame.add(m);
  }
  const postGeo = new THREE.BoxGeometry(0.13, 1.68, 0.13);
  const glowMat = new THREE.MeshBasicMaterial({ color: CYAN });
  for (let i = 0; i < 6; i++) {
    const a = Math.PI / 6 + (i * Math.PI) / 3;
    const post = new THREE.Mesh(postGeo, steel);
    post.position.set(Math.cos(a) * 1.24, 0, Math.sin(a) * 1.24);
    post.rotation.y = -a;
    const seam = new THREE.Mesh(new THREE.BoxGeometry(0.018, 1.36, 0.018), glowMat);
    seam.position.set(Math.cos(a) * 1.325, 0, Math.sin(a) * 1.325);
    frame.add(post, seam);
  }
  vault.add(frame);
  const plates = [];
  const plateShape = new THREE.Shape();
  const p = 0.62, c = 0.09;
  plateShape.moveTo(-p + c, -p).lineTo(p - c, -p).quadraticCurveTo(p, -p, p, -p + c).lineTo(p, p - c).quadraticCurveTo(p, p, p - c, p)
    .lineTo(-p + c, p).quadraticCurveTo(-p, p, -p, p - c).lineTo(-p, -p + c).quadraticCurveTo(-p, -p, -p + c, -p);
  const plateGeo = new THREE.ExtrudeGeometry(plateShape, { depth: 0.09, bevelEnabled: true, bevelThickness: 0.025, bevelSize: 0.025, bevelSegments: 3 });
  plateGeo.rotateX(Math.PI / 2);
  const outline = new THREE.BufferGeometry().setFromPoints(plateShape.getPoints(8).map((q) => V(q.x * 1.045, 0.035, q.y * 1.045)));
  const plateMat = new THREE.MeshPhysicalMaterial({ color: 0x9ec5ff, metalness: 0.85, roughness: 0.16, clearcoat: 1, clearcoatRoughness: 0.1, emissive: 0x1d4ed8, emissiveIntensity: 0.55 });
  const edgeMat = new THREE.LineBasicMaterial({ color: 0x8fe9ff });
  for (let i = 0; i < 3; i++) {
    const g = new THREE.Group();
    g.add(new THREE.Mesh(plateGeo, plateMat), new THREE.LineLoop(outline, edgeMat));
    g.rotation.y = Math.PI / 4;
    plates.push(g);
    vault.add(g);
  }

  // ------------------------------------------------------------------ the guard: a geodesic shield of hexagons

  const faces = new THREE.IcosahedronGeometry(1, 7).getAttribute("position");
  const cells = new Map(); // a corner of the triangles -> the middles of the triangles around it: a hexagon
  for (let f = 0; f < faces.count; f += 3) {
    const corners = [0, 1, 2].map((k) => V(0, 0, 0).fromBufferAttribute(faces, f + k).normalize());
    const middle = corners[0].clone().add(corners[1]).add(corners[2]).normalize();
    for (const q of corners) {
      const id = `${q.x.toFixed(3)},${q.y.toFixed(3)},${q.z.toFixed(3)}`.replace(/-0\.000/g, "0.000");
      if (!cells.has(id)) cells.set(id, { dir: q, around: [] });
      cells.get(id).around.push(middle);
    }
  }
  const at = [], dir = [], edge = [], seed = [];
  for (const { dir: d, around } of cells.values()) {
    const x = around[0].clone().sub(d.clone().multiplyScalar(around[0].dot(d))).normalize(), y = d.clone().cross(x);
    const ring = around.map((q) => ({ q, a: Math.atan2(q.dot(y), q.dot(x)) })).sort((m, n) => m.a - n.a).map(({ q }) => q.clone().lerp(d, 0.035));
    const s = Math.random();
    ring.forEach((q, i) => {
      for (const [v, e] of [[d, 0], [q, 1], [ring[(i + 1) % ring.length], 1]]) { at.push(v.x, v.y, v.z); dir.push(d.x, d.y, d.z); edge.push(e); seed.push(s); }
    });
  }
  const shieldGeo = new THREE.BufferGeometry();
  shieldGeo.setAttribute("position", new THREE.Float32BufferAttribute(at, 3));
  shieldGeo.setAttribute("aDir", new THREE.Float32BufferAttribute(dir, 3));
  shieldGeo.setAttribute("aEdge", new THREE.Float32BufferAttribute(edge, 1));
  shieldGeo.setAttribute("aSeed", new THREE.Float32BufferAttribute(seed, 1));
  const WAVES = 6, vec4s = (n, w) => Array.from({ length: n }, () => new THREE.Vector4(0, 1, 0, w));
  const guard = {
    t: { value: 0 }, wave: { value: vec4s(WAVES, -99) }, tint: { value: vec4s(WAVES, 0) }, form: { value: vec4s(WAVES, 0) },
    door: { value: vec4s(2, 0) }, scan: { value: new THREE.Vector4(-1, 0, 0, 0) }, scanTint: { value: CYAN.clone() },
  };
  const shield = new THREE.Mesh(shieldGeo, new THREE.ShaderMaterial({
    uniforms: guard, transparent: true, depthWrite: false, side: THREE.DoubleSide, blending: THREE.AdditiveBlending,
    vertexShader: `attribute vec3 aDir; attribute float aEdge, aSeed;
      uniform float t; uniform vec4 wave[${WAVES}], tint[${WAVES}], form[${WAVES}], door[2], scan; uniform vec3 scanTint;
      varying float vEdge, vSeed, vRim; varying vec3 vGlow;
      float away(vec3 d) { return acos(clamp(dot(aDir, d), -1., 1.)); }
      void main() {
        vec3 glow = vec3(0.); float push = 0., open = 0.;
        for (int i = 0; i < ${WAVES}; i++) {
          float age = t - wave[i].w; if (age < 0. || age > 4.5) continue;
          float a = away(wave[i].xyz), x = (a - age * form[i].x) / form[i].y;
          float k = (exp(-x * x) * exp(-age * 1.2) + exp(-a * a / .06) * exp(-age * 2.6) * 1.9) * tint[i].a;
          glow += tint[i].rgb * k; push -= k * .11 * form[i].z;
        }
        float near = away(scan.xyz), spot = exp(-near * near / .1) * scan.w;
        glow += scanTint * spot * (.6 + .4 * sin(t * 13. - near * 24.)); push -= spot * .05;
        for (int i = 0; i < 2; i++) open = max(open, clamp((.42 * door[i].w - away(door[i].xyz)) / .1, 0., 1.));
        vec3 p = aDir * (${R.toFixed(2)} + push + open * .35) + (position - aDir) * ${R.toFixed(2)} * (1. - open * .96);
        vec4 seen = modelViewMatrix * vec4(p, 1.);
        vRim = 1. - abs(dot(normalize(normalMatrix * aDir), normalize(-seen.xyz)));
        vEdge = aEdge; vGlow = glow;
        vSeed = .5 + .5 * sin(t * (.5 + aSeed) + aSeed * 40.);
        gl_Position = projectionMatrix * seen;
      }`,
    fragmentShader: `varying float vEdge, vSeed, vRim; varying vec3 vGlow;
      void main() {
        float w = fwidth(vEdge), line = smoothstep(.93 - w, .93 + w * .5, vEdge), rim = vRim * vRim;
        float side = gl_FrontFacing ? 1. : .34;
        vec3 ice = mix(vec3(.12, .36, 1.), vec3(.12, .85, .95), vRim * .65 + vSeed * .35);
        vec3 c = ice * side * (line * (.075 + rim * 1.05) + pow(vRim, 4.) * .34 + vSeed * vSeed * .022);
        gl_FragColor = vec4(c + vGlow * (line * 1.5 + .42 + vEdge * .3) * (side * .7 + .3), 1.);
      }`,
  }));
  world.add(shield);
  let nextWave = 0;
  function wave(d, color, { speed, width, power, dent }) {
    const i = nextWave++ % WAVES;
    guard.wave.value[i].set(d.x, d.y, d.z, now);
    guard.tint.value[i].set(color.r, color.g, color.b, power);
    guard.form.value[i].set(speed, width, dent, 0);
  }
  const doors = []; // openings for an honest batch
  const mat4 = new THREE.Matrix4(), scl = V(1, 1, 1), col = new THREE.Color(), upright = new THREE.Quaternion();
  const flat = { transparent: true, blending: THREE.AdditiveBlending, depthWrite: false, side: THREE.DoubleSide, fog: false, toneMapped: false };

  // ------------------------------------------------------------------ the two ends: the agent's key, Uniswap

  const ends = { agent: new THREE.Group(), market: new THREE.Group() };
  const wire = (geo, color) => new THREE.LineSegments(new THREE.EdgesGeometry(geo), new THREE.LineBasicMaterial({ color, transparent: true, opacity: 0.9 }));
  const agentCore = new THREE.Mesh(new THREE.OctahedronGeometry(0.25), new THREE.MeshPhysicalMaterial({ color: 0x1c2747, metalness: 0.9, roughness: 0.2, emissive: 0x8b5cf6, emissiveIntensity: 0.9 }));
  const agentWire = wire(new THREE.OctahedronGeometry(0.48), 0xa78bfa);
  const mood = new THREE.Color(0x8b5cf6);
  ends.agent.add(agentCore, agentWire);
  const marketCore = new THREE.Mesh(new THREE.TorusGeometry(0.3, 0.085, 18, 60), new THREE.MeshPhysicalMaterial({ color: 0x40204a, metalness: 0.9, roughness: 0.22, emissive: 0xff3fa4, emissiveIntensity: 0.75 }));
  const marketWire = wire(new THREE.IcosahedronGeometry(0.55, 0), 0xff8ac8);
  ends.market.add(marketCore, marketWire);
  world.add(ends.agent, ends.market);

  const lanes = new THREE.Group(); // faint dotted paths between the ends and the shield
  world.add(lanes);
  const laneMat = new THREE.PointsMaterial({ color: 0x5b7fb8, size: 0.035, transparent: true, opacity: 0.75, depthWrite: false });
  let lanePts = [];

  // ------------------------------------------------------------------ floor and stars

  const floor = new THREE.Mesh(new THREE.PlaneGeometry(60, 60), new THREE.ShaderMaterial({
    transparent: true, depthWrite: false,
    uniforms: { t: { value: 0 }, pulse: { value: -9 }, tint: { value: BLUE.clone() } },
    vertexShader: "varying vec2 p; void main(){ p = position.xy; gl_Position = projectionMatrix * modelViewMatrix * vec4(position,1.); }",
    fragmentShader: `varying vec2 p; uniform float t; uniform float pulse; uniform vec3 tint;
      float hexd(vec2 q){ q = abs(q); return max(dot(q, normalize(vec2(1.,1.7320508))), q.x); }
      void main(){
        vec2 q = p * 1.15; vec2 r = vec2(1.,1.7320508), h = r*.5;
        vec2 a = mod(q,r)-h, b = mod(q-h,r)-h; vec2 g = dot(a,a)<dot(b,b)?a:b;
        float e = smoothstep(.455,.5,hexd(g)); float d = length(p);
        float ring = exp(-pow((d - (t-pulse)*9.)/.7,2.)) * exp(-(t-pulse)*1.1);
        float fade = exp(-d*d/58.);
        vec3 c = mix(vec3(.10,.22,.48), tint, clamp(ring*1.4,0.,1.));
        gl_FragColor = vec4(c, e*fade*(.34 + ring*1.2) + ring*fade*.10);
      }`,
  }));
  floor.rotation.x = -Math.PI / 2;
  floor.position.y = -2.62;
  world.add(floor);
  const starPos = new Float32Array(900 * 3);
  for (let i = 0; i < 900; i++) {
    const u = Math.random() * 2 - 1, a = Math.random() * Math.PI * 2, r = 16 + Math.random() * 22, s = Math.sqrt(1 - u * u);
    starPos.set([Math.cos(a) * s * r, Math.abs(u) * r * 0.7 - 3, Math.sin(a) * s * r], i * 3);
  }
  const stars = new THREE.Points(new THREE.BufferGeometry().setAttribute("position", new THREE.BufferAttribute(starPos, 3)),
    new THREE.PointsMaterial({ color: 0xa9c4ff, size: 1.4, sizeAttenuation: false, transparent: true, opacity: 0.5, fog: false, depthWrite: false }));
  scene.add(stars);

  // ------------------------------------------------------------------ the shot, its trail, the sparks

  const shot = new THREE.Group();
  const calls = Array.from({ length: 5 }, () => {
    const g = new THREE.Group();
    const core = new THREE.Mesh(new THREE.BoxGeometry(0.15, 0.15, 0.15), new THREE.MeshBasicMaterial({ color: WHITE, toneMapped: false }));
    const shell = wire(new THREE.BoxGeometry(0.25, 0.25, 0.25), 0xffffff);
    g.add(core, shell);
    shot.add(g);
    return { g, core, shell, tone: new THREE.Color() };
  });
  shot.visible = false;
  world.add(shot);
  const beam = new THREE.Line(new THREE.BufferGeometry().setAttribute("position", new THREE.BufferAttribute(new Float32Array(6), 3)),
    new THREE.LineBasicMaterial({ color: 0x9af4ff, transparent: true, blending: THREE.AdditiveBlending, depthWrite: false, toneMapped: false, fog: false }));
  beam.frustumCulled = false;
  beam.visible = false;
  world.add(beam);
  const TRAIL = 34;
  const trail = new THREE.InstancedMesh(new THREE.SphereGeometry(0.06, 8, 8), new THREE.MeshBasicMaterial({ ...flat, opacity: 0.8 }), TRAIL);
  trail.frustumCulled = false;
  world.add(trail);
  const path = Array.from({ length: TRAIL }, () => V(0, -99, 0));

  const SPARKS = 420;
  const sparkPos = new Float32Array(SPARKS * 3).fill(-99), sparkCol = new Float32Array(SPARKS * 3);
  const sparkGeo = new THREE.BufferGeometry();
  sparkGeo.setAttribute("position", new THREE.BufferAttribute(sparkPos, 3));
  sparkGeo.setAttribute("color", new THREE.BufferAttribute(sparkCol, 3));
  const sparks = new THREE.Points(sparkGeo, new THREE.PointsMaterial({ size: 0.07, vertexColors: true, transparent: true, blending: THREE.AdditiveBlending, depthWrite: false, toneMapped: false, fog: false }));
  sparks.frustumCulled = false;
  world.add(sparks);
  const flying = [];
  let spare = 0;
  function burst(at, dir, color, n, speed) {
    for (let i = 0; i < n; i++) {
      const v = V(Math.random() - 0.5, Math.random() - 0.5, Math.random() - 0.5).normalize().multiplyScalar(0.55).add(dir).normalize();
      flying.push({ i: spare, p: at.clone(), v: v.multiplyScalar(speed * (0.25 + Math.random())), life: 0.5 + Math.random() * 0.8, age: 0, c: Math.random() < 0.25 ? WHITE : color });
      spare = (spare + 1) % SPARKS;
    }
  }

  // ------------------------------------------------------------------ size and labels

  let width = 1, height = 1, wide = true, half = 5.4;
  const composer = new EffectComposer(renderer, new THREE.WebGLRenderTarget(4, 4, { type: THREE.HalfFloatType, samples: 4 }));
  let sharp = 1.75; // pixels per CSS pixel at most; a slow machine gets fewer
  composer.addPass(new RenderPass(scene, camera));
  const bloom = new UnrealBloomPass(new THREE.Vector2(256, 256), 0.42, 0.55, 0.72);
  composer.addPass(bloom);
  composer.addPass(new OutputPass());
  let look = V(0, 0, 0), home = V(0, 2.6, 11);
  const flatten = Math.tan(THREE.MathUtils.degToRad(camera.fov / 2)) * 2; // world units seen per unit of distance

  function resize() {
    const r = canvas.parentElement.getBoundingClientRect();
    if (!r.width || !r.height) return;
    width = r.width; height = r.height;
    const dpr = Math.min(window.devicePixelRatio || 1, sharp);
    renderer.setPixelRatio(dpr);
    composer.setPixelRatio(dpr);
    renderer.setSize(width, height, false);
    composer.setSize(width, height);
    const f = free.getBoundingClientRect();
    wide = f.width > f.height * 1.2;
    const tall = wide ? 5.7 : 5.5, across = wide ? 9 : 7.5; // what has to fit, in world units
    const unit = Math.min(f.height / tall, f.width / across); // pixels per world unit
    half = clamp(f.width / unit / 2 - 1.05, wide ? 3.4 : 2.95, 5.6);
    home = V(0, 2.9, height / unit / flatten);
    look = V(0, wide ? -0.12 : 0.05, 0);
    backdrop((f.left - r.left + f.width / 2) / width, (f.top - r.top + f.height / 2) / height, wide ? 0.55 : 0.5);
    camera.aspect = width / height;
    camera.setViewOffset(width, height, width / 2 - (f.left - r.left + f.width / 2), height / 2 - (f.top - r.top + f.height / 2), width, height);
    ends.agent.position.set(-half, wide ? 0.35 : 1.3, wide ? 0.4 : 0.9);
    ends.market.position.set(half, wide ? 0.35 : 1.3, wide ? 0.4 : 0.9);
    lanes.children.forEach((lane) => lane.geometry.dispose());
    lanes.clear();
    lanePts = [];
    for (const [from, to] of [[ends.agent.position, edgeOf(ends.agent)], [edgeOf(ends.market), ends.market.position]]) {
      const n = 26, a = new Float32Array(n * 3);
      const pts = new THREE.Points(new THREE.BufferGeometry().setAttribute("position", new THREE.BufferAttribute(a, 3)), laneMat);
      pts.frustumCulled = false;
      lanes.add(pts);
      lanePts.push({ from: from.clone(), to: to.clone(), n, pts });
    }
    if (calm) frameOnce();
  }
  const edgeOf = (end) => end.position.clone().normalize().multiplyScalar(R);

  function placeLabels() {
    for (const [name, el] of Object.entries(labels)) {
      const at = name === "vault" ? V(0, -R - 0.24, 0) : ends[name].position.clone().add(V(0, 0.66, 0));
      world.localToWorld(at);
      at.project(camera);
      const side = el.offsetWidth / 2 + 8; // never cut by the edge of the screen
      const x = clamp(((at.x + 1) / 2) * width, side, width - side), y = ((1 - at.y) / 2) * height;
      el.style.transform = `translate(-50%, ${name === "vault" ? 0 : -100}%) translate(${x.toFixed(1)}px, ${y.toFixed(1)}px)`;
    }
  }

  // ------------------------------------------------------------------ what the page may ask for

  let state = null; // the shot in flight
  const clock = new THREE.Clock();
  let now = 0;

  function shoot(kind) {
    const honest = kind === "honest";
    const color = honest ? GREEN : RED;
    const from = ends.agent.position.clone(), to = edgeOf(ends.agent).multiplyScalar(1.17);
    calls.forEach((c) => c.tone.copy(color).lerp(WHITE, 0.45));
    path.forEach((q) => q.copy(from));
    shot.position.copy(from);
    shot.visible = true;
    mood.copy(color);
    return new Promise((arrived) => {
      state = { phase: "fly", t: now, from, to, color, honest, arrived, asked: -1, dir: to.clone().normalize() };
      if (calm) { shot.position.copy(to); state.phase = "wait"; frameOnce(); arrived(); }
      else if (!running) hurry();
    });
  }

  /** The guard answers about one call of the batch: its cube takes the colour. */
  function step(i, answer) {
    if (!state) return;
    state.asked = answer === "asking" ? i : -1;
    if (answer !== "asking") calls[i].tone.copy(answer === "allowed" ? GREEN : RED).multiplyScalar(1.5);
    if (calm) frameOnce();
  }

  /** Without motion: one still picture, the place where the batch came to in the colour of the answer. */
  function still(color) {
    guard.scan.value.set(state.dir.x, state.dir.y, state.dir.z, 1.3);
    guard.scanTint.value.copy(color);
    end();
    frameOnce();
  }

  function refuse() {
    if (!state) return;
    if (calm) return still(RED);
    const { dir, to } = state;
    wave(dir, RED, { speed: 1.35, width: 0.3, power: 1.6, dent: 1.5 }); // slow enough to be seen coming from the agent's side
    const p = V(0, 0, 0);
    calls.forEach((c) => burst(world.worldToLocal(c.g.getWorldPosition(p)), dir.clone().multiplyScalar(1.1), RED, 60, 5));
    burst(to, dir.clone().multiplyScalar(1.4), WHITE, 40, 7);
    floor.material.uniforms.pulse.value = now;
    floor.material.uniforms.tint.value.copy(RED);
    jolt = 1;
    end();
  }

  function allow() {
    if (!state) return Promise.resolve();
    if (calm) return Promise.resolve(still(GREEN));
    const out = edgeOf(ends.market);
    doors.push({ i: 0, dir: state.dir, t: now }, { i: 1, dir: out.clone().normalize(), t: now + 0.55 });
    wave(state.dir, GREEN, { speed: 2.1, width: 0.3, power: 0.6, dent: -0.4 });
    floor.material.uniforms.pulse.value = now;
    floor.material.uniforms.tint.value.copy(GREEN);
    return new Promise((done) => {
      state = { ...state, phase: "through", t: now, out, done };
      if (!running) hurry();
    });
  }

  /** A scene that stands still (scrolled away, tab in the background) must not hold up the answer. */
  function hurry() {
    if (state?.phase === "fly") {
      state.phase = "wait";
      state.t = now;
      state.arrived();
    } else if (state?.phase === "through") {
      const { done } = state;
      end();
      done();
    }
  }

  /** The chain did not answer: the shot fades, nothing is claimed. */
  function giveUp() {
    if (!state) return;
    if (calm) return still(GOLD);
    burst(state.to, state.dir.clone().multiplyScalar(0.2), GOLD, 50, 1.2);
    end();
  }

  function end() {
    state = null;
    shot.visible = false;
    beam.visible = false;
    mood.set(0x8b5cf6);
    path.forEach((q) => q.set(0, -99, 0));
  }

  // ------------------------------------------------------------------ every frame

  let jolt = 0, heat = 0;
  const pointer = { x: 0, y: 0, sx: 0, sy: 0 };
  window.addEventListener("pointermove", (e) => {
    pointer.x = (e.clientX / window.innerWidth) * 2 - 1;
    pointer.y = (e.clientY / window.innerHeight) * 2 - 1;
  }, { passive: true });

  let turn = 0, held = null; // the scene can be turned by hand and swings back
  canvas.addEventListener("pointerdown", (e) => { held = { x: e.clientX, turn }; canvas.setPointerCapture(e.pointerId); });
  canvas.addEventListener("pointermove", (e) => { if (held) turn = clamp(held.turn + (e.clientX - held.x) * 0.006, -1.1, 1.1); });
  for (const over of ["pointerup", "pointercancel"]) canvas.addEventListener(over, () => { held = null; });

  function update(dt) {
    now += dt;
    const t = now;
    if (!held) turn *= Math.exp(-dt * 1.6);
    world.rotation.y = turn;
    world.updateMatrixWorld();
    pointer.sx += (pointer.x - pointer.sx) * Math.min(1, dt * 2.5);
    pointer.sy += (pointer.y - pointer.sy) * Math.min(1, dt * 2.5);
    jolt = Math.max(0, jolt - dt * 2.6);
    const shake = jolt * jolt * 0.13;
    camera.position.set(
      home.x + Math.sin(t * 0.13) * 0.55 + pointer.sx * 0.9 + (Math.random() - 0.5) * shake,
      home.y + Math.sin(t * 0.17) * 0.18 - pointer.sy * 0.55 + (Math.random() - 0.5) * shake,
      home.z + jolt * 0.12);
    camera.lookAt(look);
    camera.updateMatrixWorld();

    frame.rotation.y = t * 0.16;
    plates.forEach((g, i) => { g.position.y = (1 - i) * 0.44 + 0.06 + Math.sin(t * 1.1 + i * 0.9) * 0.035; });
    vault.position.y = Math.sin(t * 0.6) * 0.04;
    agentWire.rotation.set(t * 0.5, t * 0.7, 0);
    agentCore.rotation.y = -t * 0.8;
    marketCore.rotation.set(t * 0.5, t * 0.8, 0);
    marketWire.rotation.set(-t * 0.25, t * 0.35, 0);
    stars.rotation.y = t * 0.006;
    floor.material.uniforms.t.value = t;
    lanePts.forEach(({ from, to, n, pts }) => {
      const a = pts.geometry.attributes.position;
      for (let i = 0; i < n; i++) {
        const k = (i + (t * 1.3) % 1) / n;
        a.setXYZ(i, from.x + (to.x - from.x) * k, from.y + (to.y - from.y) * k + Math.sin(k * Math.PI) * 0.16, from.z + (to.z - from.z) * k);
      }
      a.needsUpdate = true;
    });

    guard.t.value = t;
    guard.scan.value.w *= Math.exp(-dt * 9);
    agentCore.material.emissive.lerp(mood, calm ? 1 : Math.min(1, dt * 6));
    agentWire.material.color.copy(agentCore.material.emissive).lerp(WHITE, 0.35);
    if (state) {
      const age = t - state.t;
      let spread = 0; // how far the batch is unfolded into its five calls
      if (state.phase === "fly") {
        const k = ease(clamp(age / 0.85));
        shot.position.lerpVectors(state.from, state.to, k);
        shot.position.y += Math.sin(k * Math.PI) * 0.42;
        spread = clamp((k - 0.6) / 0.4);
        if (age >= 0.85) { state.phase = "wait"; state.t = t; state.arrived(); }
      } else if (state.phase === "wait") {
        spread = 1;
        shot.position.copy(state.to).addScaledVector(state.dir, 0.12 + Math.sin(t * 5) * 0.03);
        guard.scan.value.set(state.dir.x, state.dir.y, state.dir.z, 1);
        guard.scanTint.value.copy(CYAN);
      } else if (state.phase === "through") {
        // in through the first door, past the plates, out to the market, and back into the vault
        const inner = V(-0.2, 0.9, 1.0), back = V(0.05, 0.5, 0.2), m = ends.market.position, gate = state.out.clone().multiplyScalar(1.05);
        const legs = [[state.to, inner, 0.5], [inner, gate, 0.45], [gate, m, 0.4], [m, gate, 0.4], [gate, back, 0.55]];
        let left = age - 0.15, i = 0;
        spread = clamp(1 - age / 0.3);
        while (i < legs.length && left > legs[i][2]) left -= legs[i++][2];
        if (i === legs.length) {
          burst(back, V(0, 0.6, 0), GREEN, 70, 1.5);
          heat = 1;
          const { done } = state;
          end();
          done();
        } else if (left > 0) shot.position.lerpVectors(legs[i][0], legs[i][1], ease(clamp(left / legs[i][2])));
      }
      calls.forEach((c, i) => {
        const a = t * 5 + (i * Math.PI * 2) / 5, wide = ease(spread);
        c.g.position.set(Math.cos(a) * 0.15 * (1 - wide), Math.sin(a) * 0.15 * (1 - wide) + (2 - i) * 0.34 * wide, 0);
        c.g.rotation.set(t * 1.6 + i, t * 2.1 + i, 0);
        c.g.scale.setScalar(state?.asked === i ? 1.35 + Math.sin(t * 20) * 0.15 : 1 - 0.25 * (1 - wide));
        c.core.material.color.lerp(c.tone, calm ? 1 : Math.min(1, dt * 14));
        c.shell.material.color.copy(c.core.material.color);
      });
      beam.visible = state?.phase === "wait" && state.asked >= 0;
      if (beam.visible) {
        const b = beam.geometry.attributes.position, from = state.dir, q = calls[state.asked].g.position;
        b.setXYZ(0, from.x * R, from.y * R, from.z * R);
        b.setXYZ(1, shot.position.x + q.x, shot.position.y + q.y, shot.position.z + q.z);
        b.needsUpdate = true;
        beam.material.opacity = 0.6 + 0.4 * Math.sin(t * 40);
      }
      path.unshift(path.pop().copy(shot.position));
    }
    for (let i = 0; i < TRAIL; i++) {
      const s = state ? (1 - i / TRAIL) ** 1.6 : 0.0001;
      mat4.compose(path[i], upright, scl.set(s, s, s));
      trail.setMatrixAt(i, mat4);
      col.copy(state ? state.color : RED).multiplyScalar((1 - i / TRAIL) * 0.9);
      trail.setColorAt(i, col);
    }
    trail.instanceMatrix.needsUpdate = true;
    if (trail.instanceColor) trail.instanceColor.needsUpdate = true;

    for (let i = doors.length - 1; i >= 0; i--) {
      const o = doors[i], age = t - o.t;
      const open = age < 0 ? 0 : age < 0.35 ? ease(age / 0.35) : age < 1.9 ? 1 : 1 - ease(clamp((age - 1.9) / 0.6));
      guard.door.value[o.i].set(o.dir.x, o.dir.y, o.dir.z, open);
      if (age > 2.6) doors.splice(i, 1);
    }
    for (let i = flying.length - 1; i >= 0; i--) {
      const s = flying[i];
      s.age += dt;
      s.v.multiplyScalar(1 - dt * 1.7);
      s.p.addScaledVector(s.v, dt);
      const k = clamp(1 - s.age / s.life);
      sparkPos.set(k ? [s.p.x, s.p.y, s.p.z] : [0, -99, 0], s.i * 3);
      sparkCol.set([s.c.r * k * 1.6, s.c.g * k * 1.6, s.c.b * k * 1.6], s.i * 3);
      if (!k) flying.splice(i, 1);
    }
    sparkGeo.attributes.position.needsUpdate = true;
    sparkGeo.attributes.color.needsUpdate = true;

    heat = Math.max(0, heat - dt * 0.7);
    heart.color.copy(BLUE).lerp(GREEN, heat).lerp(RED, jolt * 0.8);
    heart.intensity = 24 + heat * 40 + jolt * 26 + Math.sin(t * 1.7) * 3;
    plateMat.emissiveIntensity = 0.55 + heat * 0.9;
    placeLabels();
  }

  function frameOnce() {
    update(1 / 60);
    composer.render();
  }

  let running = false, visible = true, slow = 0, frames = 0, ticket = 0;
  function loop() {
    if (!running) return;
    const dt = clock.getDelta();
    update(Math.min(dt, 0.5));
    composer.render();
    if (++frames > 30) slow = slow * 0.95 + (dt > 0.045 ? 0.05 : 0); // the share of slow frames
    if (slow > 0.6) lighten();
    ticket = requestAnimationFrame(loop);
  }
  /** Below some 22 frames a second the scene gives up what it can spare, one thing at a time. */
  function lighten() {
    slow = 0;
    frames = 0;
    if (sharp > 1) sharp = 1;
    else if (composer.renderTarget1.samples) for (const target of [composer.renderTarget1, composer.renderTarget2]) { target.samples = 0; target.dispose(); }
    else if (bloom.enabled) bloom.enabled = false;
    else if (sharp > 0.7) sharp = 0.7;
    else frames = -1e9;
    resize();
  }
  function wake() {
    const should = visible && !document.hidden && !calm;
    if (should && !running) { running = true; clock.getDelta(); ticket = requestAnimationFrame(loop); }
    if (!should) { running = false; cancelAnimationFrame(ticket); hurry(); } // a frame asked for before the tab was hidden would come later, next to the new one
  }
  new IntersectionObserver(([e]) => { visible = e.isIntersecting; wake(); }).observe(canvas);
  document.addEventListener("visibilitychange", wake);
  const sizes = new ResizeObserver(resize);
  sizes.observe(canvas.parentElement);
  sizes.observe(free);
  resize();
  wake();
  return { shoot, step, refuse, allow, giveUp };
}

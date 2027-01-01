/* The 3D map of Runkee: ground and houses from OpenFreeMap, the track drawn by our own shader.
   The app talks through window.R, the page answers through say(). The camera lives here: the app
   only says which stretch, where the cursor is and what to follow. */
(function () {
  'use strict';
  var map, S = {}, T = null, C = { t0: 0, t1: 0, ct: null, marks: [] }, PAD = [28, 34, 52, 28], TOP = 18.5;
  function say(o) { if (window.Runkee) window.Runkee.postMessage(JSON.stringify(o)); else (window.LOG = window.LOG || []).push(o); }

  /* ---- colours: one day palette, the night is the app's own formula ---- */
  var DAY = { land: '#f2efe9', town: '#e6e2dc', wood: '#b4d6a4', grass: '#cfe8bb', park: '#cbeac2', field: '#eef0d5',
    sand: '#f3e6bd', water: '#a9cfe0', road: '#ffffff', edge: '#c9bfb4', main: '#fbd79c', mainEdge: '#c99a55', path: '#c0805f',
    rail: '#9a9a9a', text: '#4a4642', halo: '#ffffff', house: '#d5c9bd' };
  function night(hex) {
    var c = [1, 3, 5].map(function (i) { return parseInt(hex.substr(i, 2), 16); });
    var L = .2126 * c[0] + .7152 * c[1] + .0722 * c[2];
    return '#' + c.map(function (v) { v = Math.round(Math.max(0, Math.min(255, (v - L) * .62 + (255 - L) * .8 + 26)));
      return (v < 16 ? '0' : '') + v.toString(16); }).join('');
  }
  function pal() {
    var o = {}; for (var k in DAY) o[k] = S.dark ? night(DAY[k]) : DAY[k];
    if (S.dark) { o.house = '#77746f'; o.wood = '#263322'; o.park = '#263322'; o.grass = '#2b3826'; o.water = '#3a4263'; o.road = '#4d463f'; o.edge = '#38332e'; o.main = '#66543a'; o.mainEdge = '#3d3224'; o.path = '#8a6a58'; o.text = '#d8d4ce'; o.halo = '#1f1d1b'; }
    return o;
  }

  function style() {
    var p = pal(), V = 'v', z = function () { return ['interpolate', ['exponential', 1.5], ['zoom']].concat([].slice.call(arguments)); };
    var main = ['motorway', 'trunk', 'primary', 'secondary', 'tertiary'], minor = ['minor', 'service', 'track'];
    var isIn = function (a) { return ['in', ['get', 'class'], ['literal', a]]; };
    var nm = ['coalesce', ['get', 'name']];
    var st = { version: 8, glyphs: 'https://tiles.openfreemap.org/fonts/{fontstack}/{range}.pbf',
      light: { anchor: 'viewport', color: '#ffffff', intensity: S.dark ? .28 : .3, position: [1.3, 200, 35] },
      sources: { v: { type: 'vector', url: 'https://tiles.openfreemap.org/planet' } },
      layers: [{ id: 'bg', type: 'background', paint: { 'background-color': p.land } }] };
    function add(id, type, from, paint, x) { var l = { id: id, type: type, source: V, 'source-layer': from, paint: paint }; for (var k in x || {}) l[k] = x[k]; st.layers.push(l); }
    add('town', 'fill', 'landuse', { 'fill-color': p.town }, { filter: isIn(['residential', 'commercial', 'industrial', 'retail']) });
    add('field', 'fill', 'landcover', { 'fill-color': p.field }, { filter: isIn(['farmland']) });
    add('grass', 'fill', 'landcover', { 'fill-color': p.grass }, { filter: isIn(['grass']) });
    add('park', 'fill', 'park', { 'fill-color': p.park, 'fill-opacity': .6 });
    add('wood', 'fill', 'landcover', { 'fill-color': p.wood }, { filter: isIn(['wood']) });
    add('sand', 'fill', 'landcover', { 'fill-color': p.sand }, { filter: isIn(['sand']) });
    add('river', 'line', 'waterway', { 'line-color': p.water, 'line-width': z(11, 1, 18, 8) });
    add('water', 'fill', 'water', { 'fill-color': p.water });
    add('path', 'line', 'transportation', { 'line-color': p.path, 'line-width': z(13, .6, 18, 3), 'line-dasharray': [2, 1.2] }, { minzoom: 13, filter: isIn(['path']) });
    add('minorE', 'line', 'transportation', { 'line-color': p.edge, 'line-width': z(12, .8, 18, 15) }, { minzoom: 12, filter: isIn(minor), layout: { 'line-cap': 'round', 'line-join': 'round' } });
    add('mainE', 'line', 'transportation', { 'line-color': p.mainEdge, 'line-width': z(8, 1, 18, 25) }, { filter: isIn(main), layout: { 'line-cap': 'round', 'line-join': 'round' } });
    add('minor', 'line', 'transportation', { 'line-color': p.road, 'line-width': z(12, .4, 18, 12.5) }, { minzoom: 13, filter: isIn(minor), layout: { 'line-cap': 'round', 'line-join': 'round' } });
    add('main', 'line', 'transportation', { 'line-color': p.main, 'line-width': z(8, .6, 18, 22) }, { filter: isIn(main), layout: { 'line-cap': 'round', 'line-join': 'round' } });
    add('rail', 'line', 'transportation', { 'line-color': p.rail, 'line-width': z(12, .6, 18, 3) }, { filter: isIn(['rail']) });
    add('houses', 'fill-extrusion', 'building', { 'fill-extrusion-color': p.house, 'fill-extrusion-height': ['coalesce', ['get', 'render_height'], 5],
      'fill-extrusion-base': ['coalesce', ['get', 'render_min_height'], 0], 'fill-extrusion-opacity': 1 }, { minzoom: 13 });
    var txt = { 'text-color': p.text, 'text-halo-color': p.halo, 'text-halo-width': 1.3 };
    add('street', 'symbol', 'transportation_name', txt, { minzoom: 13, layout: { 'symbol-placement': 'line', 'symbol-spacing': 120, 'text-max-angle': 45, 'text-field': nm, 'text-font': ['Noto Sans Bold'], 'text-size': 13, 'text-rotation-alignment': 'map', 'text-pitch-alignment': 'viewport' } });
    add('lake', 'symbol', 'water_name', txt, { layout: { 'text-field': nm, 'text-font': ['Noto Sans Italic'], 'text-size': 12 } });
    add('place', 'symbol', 'place', txt, { layout: { 'text-field': nm, 'text-font': ['Noto Sans Bold'], 'text-size': 13 } });
    return st;
  }

  /* ---- the track: every piece is a rounded bar in screen pixels, the stretch is cut by time
     right in the shader, so the chart may move every frame and nothing is rebuilt ---- */
  var VS = `precision highp float;
    attribute vec2 c; attribute vec3 a; attribute vec3 b; attribute vec3 k;
    uniform mat4 M; uniform vec2 px; uniform vec2 tt; uniform float w;
    varying vec2 p; varying float len; varying vec3 col;
    void main() {
      gl_Position = vec4(2., 2., 2., 1.); p = vec2(0.); len = 0.; col = k;
      if (tt.y < a.z || tt.x > b.z) return;
      float d = max(b.z - a.z, 1e-4), f0 = clamp((tt.x - a.z) / d, 0., 1.), f1 = clamp((tt.y - a.z) / d, 0., 1.);
      vec4 A = M * vec4(mix(a.xy, b.xy, f0), 0., 1.), B = M * vec4(mix(a.xy, b.xy, f1), 0., 1.);
      float e = 1e-3 * max(abs(A.w), abs(B.w)) + 1e-6;
      if (A.w < e && B.w < e) return;
      if (A.w < e) A = mix(A, B, (e - A.w) / (B.w - A.w));
      if (B.w < e) B = mix(B, A, (e - B.w) / (A.w - B.w));
      vec2 pa = A.xy / A.w * px, pb = B.xy / B.w * px, v = pb - pa;
      len = length(v);
      vec2 u = len > 1e-3 ? v / len : vec2(1., 0.), n = vec2(-u.y, u.x);
      float r = w + 1.5;
      p = vec2(c.x * len + (c.x * 2. - 1.) * r, c.y * r);
      gl_Position = vec4((pa + u * p.x + n * p.y) / px, 0., 1.);
    }`;
  var FS = `precision highp float;
    uniform vec4 one; uniform float w;
    varying vec2 p; varying float len; varying vec3 col;
    void main() {
      float al = clamp(w - length(vec2(p.x - clamp(p.x, 0., len), p.y)) + .5, 0., 1.);
      if (al <= 0.) discard;
      vec4 q = one.a < 0. ? vec4(col, 1.) : one;
      gl_FragColor = vec4(q.rgb, 1.) * q.a * al;
    }`;
  var KEY = [[0, -1], [1, -1], [0, 1], [0, 1], [1, -1], [1, 1]], ALL = 1e9;
  var track = { id: 'track', type: 'custom', renderingMode: '2d',
    onAdd: function (m, gl) {
      var pr = this.pr = gl.createProgram(), self = this;
      this.gl = gl;
      [[gl.VERTEX_SHADER, VS], [gl.FRAGMENT_SHADER, FS]].forEach(function (x) {
        var s = gl.createShader(x[0]); gl.shaderSource(s, x[1]); gl.compileShader(s);
        if (!gl.getShaderParameter(s, gl.COMPILE_STATUS) && !gl.isContextLost()) say({ e: 'fail', m: 'shader ' + gl.getShaderInfoLog(s) });
        gl.attachShader(pr, s);
      });
      gl.linkProgram(pr); this.u = {}; this.a = {};
      ['M', 'px', 'tt', 'w', 'one'].forEach(function (n) { self.u[n] = gl.getUniformLocation(pr, n); });
      ['c', 'a', 'b', 'k'].forEach(function (n) { self.a[n] = gl.getAttribLocation(pr, n); });
      this.buf = gl.createBuffer(); this.ends = gl.createBuffer(); this.n = 0; this.fill();
    },
    fill: function () {
      if (!T || !this.gl) return;
      var gl = this.gl, n = T.x.length - 1, F = new Float32Array(n * 66), o = 0;
      for (var i = 0; i < n; i++) for (var j = 0; j < 6; j++) {
        F[o++] = KEY[j][0]; F[o++] = KEY[j][1]; F[o++] = T.x[i]; F[o++] = T.y[i]; F[o++] = T.t[i]; F[o++] = T.x[i + 1]; F[o++] = T.y[i + 1]; F[o++] = T.t[i + 1];
        if (T.c) { F[o++] = T.c[i * 3] / 255; F[o++] = T.c[i * 3 + 1] / 255; F[o++] = T.c[i * 3 + 2] / 255; } else o += 3;
      }
      gl.bindBuffer(gl.ARRAY_BUFFER, this.buf); gl.bufferData(gl.ARRAY_BUFFER, F, gl.STATIC_DRAW); this.n = n * 6;
    },
    use: function (buf) {
      var gl = this.gl, a = this.a;
      gl.bindBuffer(gl.ARRAY_BUFFER, buf);
      [['c', 2, 0], ['a', 3, 2], ['b', 3, 5], ['k', 3, 8]].forEach(function (q) {
        if (a[q[0]] < 0) return;
        gl.enableVertexAttribArray(a[q[0]]); gl.vertexAttribPointer(a[q[0]], q[1], gl.FLOAT, false, 44, q[2] * 4);
      });
    },
    render: function (gl, mx) {
      if (!T || !this.n) return;
      /* coordinates from the middle of the track: whole-world ones are too coarse for floats */
      var m = new Float32Array(16), k = T.k, i;
      for (i = 0; i < 4; i++) { m[i] = mx[i] * k; m[4 + i] = mx[4 + i] * k; m[8 + i] = mx[8 + i] * k; m[12 + i] = mx[i] * T.ox + mx[4 + i] * T.oy + mx[12 + i]; }
      var u = this.u, r = map.getPixelRatio(), cv = map.getCanvas(), W = S, self = this;
      gl.useProgram(this.pr); this.use(this.buf);
      gl.uniformMatrix4fv(u.M, false, m); gl.uniform2f(u.px, cv.width / 2, cv.height / 2);
      gl.disable(gl.DEPTH_TEST); gl.disable(gl.STENCIL_TEST); gl.disable(gl.CULL_FACE); gl.enable(gl.BLEND); gl.blendEquation(gl.FUNC_ADD); gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
      function draw(n, t0, t1, width, one) {
        gl.uniform2f(u.tt, t0, t1); gl.uniform1f(u.w, width * r / 2); gl.uniform4fv(u.one, one || [0, 0, 0, -1]); gl.drawArrays(gl.TRIANGLES, 0, n);
      }
      draw(this.n, -ALL, ALL, W.thinW, W.thin);
      (C.marks.length ? C.marks : [[C.t0, C.t1]]).forEach(function (s) { draw(self.n, s[0], s[1], W.rimW, W.rim); draw(self.n, s[0], s[1], W.boldW, W.bold); });
      /* ticks across the track at both ends of the stretch */
      var F = [];
      if (C.t1 > C.t0) [[C.t0, C.t0 + 4], [C.t1 - 4, C.t1]].forEach(function (e, n) {
        var p = map.project(pt(n ? e[1] : e[0])), a = map.project(pt(e[0])), b = map.project(pt(e[1])), dx = b.x - a.x, dy = b.y - a.y, l = Math.hypot(dx, dy);
        if (l < .2) { dx = 1; dy = 0; l = 1; }
        var nx = -dy / l * 4, ny = dx / l * 4;
        KEY.forEach(function (q) { F.push(q[0], q[1], p.x - nx, p.y - ny, 0, p.x + nx, p.y + ny, 1, 0, 0, 0); });
      });
      if (F.length) {
        gl.bindBuffer(gl.ARRAY_BUFFER, this.ends); gl.bufferData(gl.ARRAY_BUFFER, new Float32Array(F), gl.DYNAMIC_DRAW); this.use(this.ends);
        gl.uniformMatrix4fv(u.M, false, [2 * r / cv.width, 0, 0, 0, 0, -2 * r / cv.height, 0, 0, 0, 0, 1, 0, -1, 1, 0, 1]);
        draw(F.length / 11, -1, 2, 5, [1, 1, 1, 1]); draw(F.length / 11, -1, 2, 3, [.898, .224, .208, 1]);
      }
    } };

  /* ---- where the track is at a time; the whole number and the share to the next point ---- */
  function at(t) {
    var a = 0, b = T.t.length - 1;
    if (t <= T.t[0]) return 0;
    if (t >= T.t[b]) return b;
    while (b - a > 1) { var m = (a + b) >> 1; if (T.t[m] <= t) a = m; else b = m; }
    return a + (t - T.t[a]) / Math.max(1e-6, T.t[b] - T.t[a]);
  }
  function xy(t) { var f = at(t), i = Math.floor(f), j = Math.min(i + 1, T.t.length - 1), k = f - i; return [T.x[i] + (T.x[j] - T.x[i]) * k, T.y[i] + (T.y[j] - T.y[i]) * k]; }
  function ll(p) { return new maplibregl.MercatorCoordinate(T.ox + p[0] * T.k, T.oy + p[1] * T.k).toLngLat(); }
  function pt(t) { return ll(xy(t)); }
  function mid() { var m = maplibregl.MercatorCoordinate.fromLngLat(map.getCenter()); return [(m.x - T.ox) / T.k, (m.y - T.oy) / T.k]; }

  /* a tilted map is lower on the screen than it is deep, but what is near grows (the camera stands
     1.5 heights away): how high one unit of the near half comes out at the edge */
  function squeeze(pitch) { var a = pitch * Math.PI / 180; return Math.min(1, Math.cos(a) + Math.sin(a) / 3); }
  function size() { var e = document.getElementById('m'); return [e.clientWidth, e.clientHeight]; }

  /* the camera that puts the points between a and b on the screen, turned and tilted */
  function fit(a, b, bearing, pitch, pad) {
    var h = bearing * Math.PI / 180, c = Math.cos(h), s = Math.sin(h), x0 = ALL, x1 = -ALL, y0 = ALL, y1 = -ALL;
    function take(p) { var x = p[0] * c + p[1] * s, y = -p[0] * s + p[1] * c; x0 = Math.min(x0, x); x1 = Math.max(x1, x); y0 = Math.min(y0, y); y1 = Math.max(y1, y); }
    take(xy(a)); take(xy(b));
    for (var i = Math.ceil(at(a)), e = Math.floor(at(b)); i <= e; i++) take([T.x[i], T.y[i]]);
    var z = size(), w = z[0] - pad[0] - pad[2], hh = z[1] - pad[1] - pad[3];
    var sc = Math.min(w / Math.max(x1 - x0, 1e-9), hh / Math.max((y1 - y0) * squeeze(pitch), 1e-9)) / T.k / 512, mx = (x0 + x1) / 2, my = (y0 + y1) / 2;
    return { at: [mx * c - my * s, mx * s + my * c], zoom: Math.max(3, Math.min(TOP, Math.log2(sc))) };
  }
  function fitNow(all) { return all ? fit(T.t[0], T.t[T.t.length - 1], map.getBearing(), map.getPitch(), [24, 24, 24, 24]) : fit(C.t0, C.t1, map.getBearing(), map.getPitch(), PAD); }

  /* ---- gliding: the runner and the camera close the same share of the gap every millisecond ---- */
  var RUN = null, runTo = null, camTo = null, zoomTo = null, turning = false, busy = false, last = 0, fingers = 0;
  function wake() { if (!busy && map) { busy = true; last = 0; requestAnimationFrame(step); } }
  function step(now) {
    var dt = last ? Math.min(100, now - last) : 16, go = false; last = now;
    if (!T) { busy = false; return; }
    if (runTo) {
      var k = 1 - Math.exp(-dt / 70), dx = runTo[0] - RUN[0], dy = runTo[1] - RUN[1];
      if (Math.hypot(dx, dy) * T.m < .05) RUN = runTo; else { RUN = [RUN[0] + dx * k, RUN[1] + dy * k]; go = true; }
    }
    if ((camTo || zoomTo != null || turning) && !fingers) {
      var c = mid(), z = map.getZoom(), px = 1 / (512 * Math.pow(2, z) * T.k), ex = camTo ? camTo[0] - c[0] : 0, ey = camTo ? camTo[1] - c[1] : 0, ez = zoomTo == null ? 0 : zoomTo - z, b = turning ? map.getBearing() : 0;
      if (Math.abs(ex) < px * .3 && Math.abs(ey) < px * .3 && Math.abs(ez) < .0003 && Math.abs(b) < .1) { if (turning) map.setBearing(0); still(); }
      else {
        var q = 1 - Math.exp(-dt / 100), qz = 1 - Math.exp(-dt / (ez < 0 ? 90 : 300));
        var v = { center: ll([c[0] + ex * q, c[1] + ey * q]), zoom: z + ez * qz }; if (turning) v.bearing = b * (1 - q); map.jumpTo(v); go = true;
      }
    }
    map.triggerRepaint();
    if (go) requestAnimationFrame(step); else busy = false;
  }
  function still() { camTo = zoomTo = null; turning = false; }

  /* ---- to the app: where the runner stands on the screen, how the map is turned ---- */
  var beat = [], was = 0;
  function post() {
    if (!T) return;
    var q = RUN ? map.project(ll(RUN)) : null;
    say({ e: 'run', x: q ? q.x : null, y: q ? q.y : null, b: map.getBearing(), p: map.getPitch() });
    if (S.meter) { /* Lab: time between two pictures while the map moves */
      var now = performance.now(), d = now - was; was = now;
      if (d < 120) beat.push(Math.round(d * 10) / 10);
      if (beat.length >= 60) { say({ e: 'ms', l: beat }); beat = []; }
    }
  }

  /* the passes of the route on the screen: the same frame that fit() fills */
  var zoomWas = 0, asked = false;
  function seen() {
    asked = false;
    var c = mid(), h = map.getBearing() * Math.PI / 180, cs = Math.cos(h), sn = Math.sin(h), px = 1 / (512 * Math.pow(2, map.getZoom()) * T.k), z = size();
    var w = z[0] / 2 * px, hh = z[1] / 2 * px / squeeze(map.getPitch()), out = [], a = -1, l = -1;
    for (var i = 0; i < T.x.length; i++) {
      var x = T.x[i] - c[0], y = T.y[i] - c[1];
      if (Math.abs(x * cs + y * sn) <= w && Math.abs(-x * sn + y * cs) <= hh) { if (a < 0) a = i; l = i; }
      else if (a >= 0 && T.t[i] - T.t[l] > 15) { out.push([T.t[a], T.t[l]]); a = -1; }
    }
    if (a >= 0) out.push([T.t[a], T.t[l]]);
    say({ e: 'seen', r: out });
  }

  /* ---- fingers ---- */
  var hold = null, picking = false, picked = 0;
  function spot(t) { var b = map.getContainer().getBoundingClientRect(); return map.unproject([t.clientX - b.left, t.clientY - b.top]); }
  function touch() {
    var el = map.getCanvasContainer(), x0 = 0, y0 = 0;
    function drop() { clearTimeout(hold); hold = null; }
    function up(e) {
      fingers = e.touches.length; drop();
      if (picking && !fingers) { picking = false; picked = performance.now(); map.dragPan.enable(); say({ e: 'sel1' }); }
      if (!fingers && Math.abs(map.getZoom() - zoomWas) >= .05) setTimeout(function () { if (!fingers) seen(); }, 300);
    }
    el.addEventListener('touchstart', function (e) {
      if (!fingers) { zoomWas = map.getZoom(); map.stop(); }
      fingers = e.touches.length; still(); drop();
      if (fingers !== 1) return;
      var t = e.touches[0]; x0 = t.clientX; y0 = t.clientY;
      hold = setTimeout(function () { hold = null; picking = true; map.dragPan.disable(); var p = spot(t); say({ e: 'sel0', lo: p.lng, la: p.lat }); }, 500);
    }, { passive: true, capture: true });
    el.addEventListener('touchmove', function (e) {
      var t = e.touches[0];
      if (hold && Math.hypot(t.clientX - x0, t.clientY - y0) > 10) drop();
      if (picking) { var p = spot(t); say({ e: 'sel', lo: p.lng, la: p.lat }); }
    }, { passive: true, capture: true });
    el.addEventListener('touchend', up, { passive: true }); el.addEventListener('touchcancel', up, { passive: true });
    ['dragstart', 'zoomstart', 'rotatestart', 'pitchstart'].forEach(function (n) { map.on(n, function (e) { if (e.originalEvent) say({ e: 'hand' }); }); });
    map.on('click', function (e) { if (performance.now() - picked > 400) say({ e: 'tap', lo: e.lngLat.lng, la: e.lngLat.lat }); });
    map.on('zoom', function () { if (fingers > 1 && !asked && Math.abs(map.getZoom() - zoomWas) >= .05) { asked = true; requestAnimationFrame(seen); } });
  }

  /* ---- flags: pictures the app has drawn ---- */
  var flags = [];
  function setFlags(l) {
    flags.forEach(function (f) { f.m.remove(); });
    flags = l.map(function (f) {
      var i = new Image(); i.src = f.src; i.style.width = f.w + 'px'; i.style.height = f.h + 'px'; i.style.pointerEvents = 'none';
      return { i: i, f: f, m: new maplibregl.Marker({ element: i, anchor: 'top-left', offset: [f.dx, f.dy] }).setLngLat(pt(f.t)).addTo(map) };
    });
  }

  window.R = {
    /* everything before the first picture: the track, the stretch, the look */
    start: function (o) {
      S = o.look; R.track(o.track); for (var k in o.at) C[k] = o.at[k];
      if (C.ct != null) RUN = runTo = xy(C.ct);
      var v = fit(C.t0, C.t1, 0, o.pitch, PAD), got = false;
      try {
        map = window.MAP = new maplibregl.Map({ container: 'm', style: style(), center: ll(RUN || v.at), zoom: v.zoom, pitch: o.pitch, bearing: 0, maxPitch: 65, maxZoom: 19,
          antialias: true, attributionControl: false, fadeDuration: 0, pixelRatio: o.ratio, preserveDrawingBuffer: !!window.KEEP });
      } catch (e) { say({ e: 'fail', m: String(e && e.message || e) }); return; }
      /* the map keeps the errors of its picture to itself */
      var paint = track.render;
      track.render = function (gl, mx) { try { paint.call(track, gl, mx); } catch (x) { track.render = function () {}; say({ e: 'fail', m: String(x) }); } };
      map.on('style.load', function () { map.addLayer(track); setFlags(o.flags || []); });
      map.on('render', post);
      map.on('sourcedata', function (e) { if (!got && e.tile) { got = true; say({ e: 'ready' }); } });
      map.on('error', function (e) { if (!got) say({ e: 'fail', m: String(e.error && e.error.message || e) }); });
      map.on('webglcontextlost', function () { say({ e: 'lost' }); });
      map.keyboard.disable(); map.doubleClickZoom.disable(); touch();
    },
    track: function (o) {
      var n = o.t.length, i, M = maplibregl.MercatorCoordinate, a = M.fromLngLat([o.lo[n >> 1], o.la[n >> 1]]);
      T = { t: o.t, c: o.c, x: new Float64Array(n), y: new Float64Array(n), ox: a.x, oy: a.y, k: 1e-4 };
      T.m = T.k / a.meterInMercatorCoordinateUnits(); /* metres in one of our units */
      for (i = 0; i < n; i++) { var q = M.fromLngLat([o.lo[i], o.la[i]]); T.x[i] = (q.x - a.x) / T.k; T.y[i] = (q.y - a.y) / T.k; }
      if (o.look) S = o.look;
      RUN = runTo = null; still();
      track.fill(); if (map) map.triggerRepaint();
    },
    /* go: 1 the runner to the middle, 2 the zoom to the stretch */
    set: function (o, go) {
      for (var k in o) C[k] = o[k];
      if (!map || !T) return;
      if (C.ct == null) RUN = runTo = null;
      else { runTo = xy(C.ct); if (!RUN || Math.hypot(runTo[0] - RUN[0], runTo[1] - RUN[1]) * T.m >= 600) RUN = runTo; }
      if (go && !fingers) {
        if (map.isEasing()) map.stop();
        if (go & 2) zoomTo = fitNow(false).zoom;
        if (go & 1) camTo = runTo;
      }
      wake();
    },
    fit: function (all) { still(); var v = fitNow(all); map.easeTo({ center: ll(v.at), zoom: v.zoom, duration: 400 }); },
    north: function () { map.stop(); turning = true; wake(); },
    flags: function (l) { if (map) setFlags(l); },
    /* a picture of the map for "Share" */
    snap: function () {
      map.once('render', function () {
        var s = map.getCanvas(), c = document.createElement('canvas'), g = c.getContext('2d'), r = map.getPixelRatio(); c.width = s.width; c.height = s.height; g.drawImage(s, 0, 0);
        flags.forEach(function (f) { var p = map.project(f.m.getLngLat()); g.drawImage(f.i, (p.x + f.f.dx) * r, (p.y + f.f.dy) * r, f.f.w * r, f.f.h * r); });
        say({ e: 'snap', d: c.toDataURL('image/jpeg', .93).split(',')[1] });
      });
      map.triggerRepaint();
    }
  };
  window.onerror = function (m) { say({ e: 'log', m: String(m) }); };
  say({ e: 'page' });
})();

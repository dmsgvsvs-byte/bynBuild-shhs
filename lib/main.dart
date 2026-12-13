import 'dart:math' as m;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

const W = 1050.0, H = 680.0, GH = 62.0, BR = 7.0, PR = 13.0;
const GK_COLORS = [Color(0xFF76FF03), Color(0xFF00E5FF)];

double _h(double a, double b) => m.sqrt(a * a + b * b);
double _d(double a, double b, double c, double d) => _h(a - c, b - d);
double cl(double v, double lo, double hi) => v < lo ? lo : (v > hi ? hi : v);

class TeamDef {
  final String name;
  final Color color;
  const TeamDef(this.name, this.color);
}

const teams = [
  TeamDef('الصقور', Color(0xFFE53935)),
  TeamDef('النسور', Color(0xFF1E88E5)),
  TeamDef('الفهود', Color(0xFFFB8C00)),
  TeamDef('النمور', Color(0xFF8E24AA)),
  TeamDef('الذئاب', Color(0xFFECEFF1)),
  TeamDef('الفرسان', Color(0xFF37474F)),
];

class Cfg {
  final int me, opp, diff, mins;
  const Cfg(this.me, this.opp, this.diff, this.mins);
}

// ---------------- Game engine ----------------

class P {
  final int team, role; // role: 0 حارس، 1 دفاع، 2 وسط يسار، 3 وسط يمين، 4 مهاجم
  double x = 0, y = 0, vx = 0, vy = 0, fx = 1, fy = 0;
  double stun = 0, noPick = 0, tackleCd = 0, think = 0, hold = 0, saveCd = 0;
  P(this.team, this.role);
  void tick(double dt) {
    stun = m.max(0.0, stun - dt);
    noPick = m.max(0.0, noPick - dt);
    tackleCd = m.max(0.0, tackleCd - dt);
    saveCd = m.max(0.0, saveCd - dt);
    think -= dt;
  }
}

class Pulse extends ChangeNotifier {
  void ping() => notifyListeners();
}

const form = [
  [0.04, 0.5],
  [0.22, 0.5],
  [0.40, 0.25],
  [0.40, 0.75],
  [0.66, 0.5],
];

class Game extends ChangeNotifier {
  final Cfg cfg;
  final rnd = m.Random();
  final hud = Pulse();
  late final List<P> ps;
  late final double duration;
  double bx = W / 2, by = H / 2, bvx = 0, bvy = 0, roll = 0, blockCd = 0;
  P? owner;
  P? ctrl;
  int lastTeam = -1;
  final score = [0, 0];
  double elapsed = 0;
  int state = 0; // 0 استعداد، 1 لعب، 2 هدف، 3 نهاية
  double stateT = 1.4;
  bool paused = false;
  String banner = '';
  int conceded = 0;
  double lockT = 0;
  double mx = 0, my = 0;
  bool sprint = false, charging = false;
  double charge = 0;
  bool passReq = false, switchReq = false;
  double camX = W / 2, camY = H / 2;
  int _sec = -1;

  Game(this.cfg) {
    duration = cfg.mins * 60.0;
    ps = [for (var t = 0; t < 2; t++) for (var r = 0; r < 5; r++) P(t, r)];
    kickoff(0);
  }

  double get aiSpeed => const [0.85, 0.95, 1.05][cfg.diff];
  double get tackleCh => const [0.25, 0.4, 0.55][cfg.diff];
  double get gkSkill => const [0.45, 0.62, 0.78][cfg.diff];
  double get aimErr => const [40.0, 22.0, 10.0][cfg.diff];
  bool get userHasBall => owner != null && owner!.team == 0;

  double homeX(P p, double shift) {
    final f = cl(form[p.role][0] + shift, 0.04, 0.92);
    return p.team == 0 ? f * W : (1 - f) * W;
  }

  double homeY(P p) => form[p.role][1] * H;

  void kickoff(int team) {
    for (final p in ps) {
      p.vx = p.vy = 0;
      p.stun = p.noPick = p.tackleCd = p.hold = p.saveCd = 0;
      if (p.role == 0) {
        p.x = p.team == 0 ? 30 : W - 30;
        p.y = H / 2;
      } else {
        p.x = homeX(p, 0);
        p.y = homeY(p);
      }
      p.fx = p.team == 0 ? 1 : -1;
      p.fy = 0;
    }
    final k = ps[team * 5 + 4];
    k.x = W / 2 + (team == 0 ? -16 : 16);
    k.y = H / 2;
    owner = k;
    bx = k.x + k.fx * (PR + BR + 1);
    by = k.y;
    bvx = bvy = 0;
    lastTeam = team;
    ctrl = ps[4];
    lockT = 0;
    state = 0;
    stateT = 1.4;
    banner = elapsed == 0 ? 'استعد!' : '';
    hud.ping();
  }

  void update(double dt) {
    if (paused || state == 3) return;
    if (state == 0) {
      stateT -= dt;
      if (stateT <= 0) {
        state = 1;
        banner = '';
        hud.ping();
      }
      notifyListeners();
      return;
    }
    if (state == 2) {
      stateT -= dt;
      if (stateT <= 0) kickoff(conceded);
      notifyListeners();
      return;
    }
    elapsed += dt;
    if (elapsed >= duration) {
      elapsed = duration;
      state = 3;
      charging = false;
      hud.ping();
      notifyListeners();
      return;
    }
    final s = elapsed.floor();
    if (s != _sec) {
      _sec = s;
      hud.ping();
    }
    for (final p in ps) {
      p.tick(dt);
    }
    blockCd -= dt;
    lockT -= dt;
    if (charging) charge += dt;
    userControl(dt);
    final chaser = <P?>[null, null];
    for (var t = 0; t < 2; t++) {
      var bd = 1e9;
      for (final p in ps) {
        if (p.team != t || p.role == 0) continue;
        final d = _d(p.x, p.y, bx, by);
        if (d < bd) {
          bd = d;
          chaser[t] = p;
        }
      }
    }
    if (chaser[0] == ctrl) chaser[0] = null;
    for (final p in ps) {
      if (p != ctrl) ai(p, dt, chaser[p.team]);
    }
    integrate(dt);
    separate();
    ballStep(dt);
    notifyListeners();
  }

  // ----- user -----

  void userControl(double dt) {
    final o = owner;
    if (o != null && o.team == 0 && o.role != 0) {
      ctrl = o;
    } else if (lockT <= 0 || ctrl == null) {
      P? best;
      var bd = 1e9;
      for (final p in ps) {
        if (p.team != 0 || p.role == 0) continue;
        final d = _d(p.x, p.y, bx, by);
        if (d < bd) {
          bd = d;
          best = p;
        }
      }
      if (ctrl == null || ctrl!.role == 0) {
        ctrl = best;
      } else if (best != null &&
          best != ctrl &&
          bd < _d(ctrl!.x, ctrl!.y, bx, by) - 30) {
        ctrl = best;
      }
    }
    if (switchReq) {
      switchReq = false;
      P? best;
      var bd = 1e9;
      for (final p in ps) {
        if (p.team != 0 || p.role == 0 || p == ctrl) continue;
        final d = _d(p.x, p.y, bx, by);
        if (d < bd) {
          bd = d;
          best = p;
        }
      }
      if (best != null) {
        ctrl = best;
        lockT = 1.0;
      }
    }
    final c = ctrl!;
    var ix = mx, iy = my;
    final len = _h(ix, iy);
    if (len > 1) {
      ix /= len;
      iy /= len;
    }
    if (len < 0.12) {
      ix = 0;
      iy = 0;
    }
    var spd = 150.0 * (sprint ? 1.35 : 1.0);
    if (owner == c) spd *= 0.94;
    steer(c, ix * spd, iy * spd, dt);
    if (passReq) {
      passReq = false;
      userPass(c);
    }
  }

  void userPass(P c) {
    if (owner != c) {
      tackle(c, 0.7);
      return;
    }
    var ux = mx, uy = my;
    final len = _h(ux, uy);
    if (len < 0.25) {
      ux = c.fx;
      uy = c.fy;
    } else {
      ux /= len;
      uy /= len;
    }
    P? best;
    var bs = -1e9;
    for (final q in ps) {
      if (q.team != 0 || q == c) continue;
      final dx = q.x - c.x, dy = q.y - c.y;
      final d = _h(dx, dy);
      if (d < 30) continue;
      final cs = (dx * ux + dy * uy) / d;
      if (cs < 0.55) continue;
      final sc = cs * 300 - d * 0.25 - (q.role == 0 ? 150 : 0);
      if (sc > bs) {
        bs = sc;
        best = q;
      }
    }
    if (best != null) {
      passTo(c, best);
      if (best.role != 0) {
        ctrl = best;
        lockT = 0.7;
      }
    } else {
      kick(c, ux, uy, 260);
    }
  }

  void shootRelease() {
    if (!charging) return;
    charging = false;
    final power = 0.3 + 0.7 * cl(charge / 0.9, 0, 1);
    charge = 0;
    if (state != 1) return;
    final c = ctrl;
    if (c == null) return;
    final can = owner == c ||
        (owner == null && _d(c.x, c.y, bx, by) < PR + BR + 12);
    if (!can) return;
    final len = _h(mx, my);
    double dx, dy;
    if (len > 0.5 && mx < 0) {
      dx = mx;
      dy = my;
    } else {
      final ay = H / 2 +
          (my.abs() > 0.15 ? my * (GH - 8) : (rnd.nextDouble() - 0.5) * 20) +
          (rnd.nextDouble() - 0.5) * 2 * power * 18;
      dx = W - c.x;
      dy = ay - c.y;
    }
    kick(c, dx, dy, 380 + 300 * power);
  }

  // ----- actions -----

  void kick(P p, double dx, double dy, double sp) {
    final l = _h(dx, dy);
    if (l < 1e-6) {
      dx = p.fx;
      dy = p.fy;
    } else {
      dx /= l;
      dy /= l;
    }
    owner = null;
    bvx = dx * sp;
    bvy = dy * sp;
    lastTeam = p.team;
    p.noPick = 0.35;
    bx = p.x + dx * (PR + BR + 2);
    by = p.y + dy * (PR + BR + 2);
  }

  void passTo(P f, P t) {
    final lx = t.x + t.vx * 0.35, ly = t.y + t.vy * 0.35;
    final d = _d(f.x, f.y, lx, ly);
    kick(f, lx - f.x, ly - f.y, cl(d * 1.1 + 120, 200, 330));
  }

  void tackle(P t, double chance) {
    final o = owner;
    if (o == null || o.team == t.team || t.tackleCd > 0) return;
    if (_d(t.x, t.y, o.x, o.y) > PR * 2 + 10) return;
    t.tackleCd = 0.8;
    if (rnd.nextDouble() < chance) {
      owner = t;
      o.noPick = 0.7;
      o.stun = 0.35;
      lastTeam = t.team;
      if (t.team == 0 && t.role != 0) {
        ctrl = t;
        lockT = 0.5;
      }
    }
  }

  void steer(P p, double dvx, double dvy, double dt) {
    if (p.stun > 0) {
      dvx = 0;
      dvy = 0;
    }
    final k = m.min(1.0, 9 * dt);
    p.vx += (dvx - p.vx) * k;
    p.vy += (dvy - p.vy) * k;
  }

  void steerTo(P p, double tx, double ty, double sp, double dt) {
    final dx = tx - p.x, dy = ty - p.y;
    final d = _h(dx, dy);
    if (d < 4) {
      steer(p, 0, 0, dt);
    } else {
      final s = sp * m.min(1.0, d / 40);
      steer(p, dx / d * s, dy / d * s, dt);
    }
  }

  // ----- AI -----

  void ai(P p, double dt, P? chaser) {
    if (p.role == 0) {
      gk(p, dt);
      return;
    }
    final spd = 150.0 * (p.team == 1 ? aiSpeed : 0.95);
    final o = owner;
    if (o == p) {
      carrier(p, dt, spd);
      return;
    }
    double tx, ty, sp = spd;
    if (o != null && o.team == p.team) {
      tx = homeX(p, p.role == 1 ? 0.08 : 0.18);
      ty = homeY(p) + (o.y - homeY(p)) * 0.3;
      sp = spd * 0.9;
    } else if (o != null) {
      if (chaser == p) {
        tx = o.x + o.vx * 0.25;
        ty = o.y + o.vy * 0.25;
        sp = spd * 1.05;
        tackle(p, p.team == 1 ? tackleCh : 0.4);
      } else {
        tx = homeX(p, -0.05) + (bx - homeX(p, -0.05)) * 0.3;
        ty = homeY(p) + (by - homeY(p)) * 0.3;
        sp = spd * 0.85;
      }
    } else {
      if (chaser == p) {
        tx = bx + bvx * 0.3;
        ty = by + bvy * 0.3;
        sp = spd * 1.05;
      } else {
        tx = homeX(p, 0) + (bx - homeX(p, 0)) * 0.3;
        ty = homeY(p) + (by - homeY(p)) * 0.25;
        sp = spd * 0.85;
      }
    }
    steerTo(p, tx, ty, sp, dt);
  }

  void carrier(P p, double dt, double spd) {
    final goalX = p.team == 0 ? W : 0.0;
    final dg = _d(p.x, p.y, goalX, H / 2);
    P? opp;
    var od = 1e9;
    for (final q in ps) {
      if (q.team == p.team) continue;
      final d = _d(p.x, p.y, q.x, q.y);
      if (d < od) {
        od = d;
        opp = q;
      }
    }
    var dx = goalX - p.x, dy = (H / 2 - p.y) * 0.6;
    var l = _h(dx, dy);
    dx /= l;
    dy /= l;
    if (opp != null && od < 75) {
      var ax = p.x - opp.x, ay = p.y - opp.y;
      final al = _h(ax, ay);
      if (al > 1e-6) {
        ax /= al;
        ay /= al;
        dx += ax * 0.9;
        dy += ay * 0.9;
        l = _h(dx, dy);
        dx /= l;
        dy /= l;
      }
    }
    steer(p, dx * spd * 0.95, dy * spd * 0.95, dt);
    if (p.think <= 0) {
      p.think = 0.3 + rnd.nextDouble() * 0.3;
      if (dg < 300 && (rnd.nextDouble() < 0.55 || od < 65)) {
        aiShoot(p);
      } else if ((od < 60 && rnd.nextDouble() < 0.7) ||
          rnd.nextDouble() < 0.1) {
        final q = bestMate(p);
        if (q != null) passTo(p, q);
      }
    }
  }

  void aiShoot(P p) {
    final goalX = p.team == 0 ? W : 0.0;
    final g = ps[(1 - p.team) * 5];
    final side = g.y > H / 2 ? -1.0 : 1.0;
    final ay = H / 2 +
        side * (GH - 22) +
        (rnd.nextDouble() - 0.5) * 2 * aimErr;
    kick(p, goalX - p.x, ay - p.y, 430 + rnd.nextDouble() * 170);
  }

  P? bestMate(P p) {
    final dirT = p.team == 0 ? 1.0 : -1.0;
    P? best;
    var bs = -1e9;
    for (final q in ps) {
      if (q.team != p.team || q == p || q.role == 0) continue;
      final d = _d(p.x, p.y, q.x, q.y);
      if (d < 60 || d > 420) continue;
      var open = 1e9;
      for (final o in ps) {
        if (o.team == p.team) continue;
        open = m.min(open, _d(q.x, q.y, o.x, o.y));
      }
      final ahead = (q.x - p.x) * dirT;
      var sc = ahead * 0.8 + m.min(open, 200) * 0.6 - d * 0.2;
      if (ahead < -60) sc -= 200;
      if (sc > bs) {
        bs = sc;
        best = q;
      }
    }
    return bs > -50 ? best : null;
  }

  void gk(P p, double dt) {
    final gx = p.team == 0 ? 30.0 : W - 30;
    final line = p.team == 0 ? 0.0 : W;
    final skill = p.team == 1 ? gkSkill : 0.6;
    if (owner == p) {
      p.hold += dt;
      steer(p, 0, 0, dt);
      if (p.hold > 0.9) {
        p.hold = 0;
        final mates =
            ps.where((q) => q.team == p.team && q.role != 0).toList();
        final q = mates[rnd.nextInt(mates.length)];
        passTo(p, q);
        if (p.team == 0) {
          ctrl = q;
          lockT = 0.8;
        }
      }
      return;
    }
    double tx = gx, ty = H / 2;
    final bsp = _h(bvx, bvy);
    if (owner == null &&
        (bx - line).abs() < 170 &&
        (by - H / 2).abs() < 150 &&
        bsp < 220) {
      tx = bx;
      ty = by;
    } else {
      ty = H / 2 + (by - H / 2) * 0.4;
      final toward = p.team == 0 ? bvx < -150 : bvx > 150;
      if (toward) {
        final t = (gx - bx) / bvx;
        if (t > 0 && t < 1.6) ty = by + bvy * t;
      }
      ty = cl(ty, H / 2 - GH + 8, H / 2 + GH - 8);
    }
    steerTo(p, tx, ty, 140 + 70 * skill, dt);
  }

  // ----- physics -----

  void integrate(double dt) {
    for (final p in ps) {
      p.x = cl(p.x + p.vx * dt, PR, W - PR);
      p.y = cl(p.y + p.vy * dt, PR, H - PR);
      final s = _h(p.vx, p.vy);
      if (s > 20) {
        final k = m.min(1.0, 14 * dt);
        p.fx += (p.vx / s - p.fx) * k;
        p.fy += (p.vy / s - p.fy) * k;
        final l = _h(p.fx, p.fy);
        if (l > 1e-6) {
          p.fx /= l;
          p.fy /= l;
        }
      }
    }
  }

  void separate() {
    for (var i = 0; i < ps.length; i++) {
      for (var j = i + 1; j < ps.length; j++) {
        final a = ps[i], b = ps[j];
        final dx = b.x - a.x, dy = b.y - a.y;
        final d = _h(dx, dy);
        if (d < PR * 2 && d > 0.01) {
          final push = (PR * 2 - d) / 2;
          a.x -= dx / d * push;
          a.y -= dy / d * push;
          b.x += dx / d * push;
          b.y += dy / d * push;
        }
      }
    }
  }

  void goal(int t) {
    score[t]++;
    state = 2;
    stateT = 2.8;
    banner = 'هدف لـ ${teams[t == 0 ? cfg.me : cfg.opp].name}!';
    conceded = 1 - t;
    bvx = bvy = 0;
    owner = null;
    charging = false;
    hud.ping();
    HapticFeedback.mediumImpact();
  }

  void ballStep(double dt) {
    final o = owner;
    if (o != null) {
      bx = cl(o.x + o.fx * (PR + BR + 1), BR, W - BR);
      by = cl(o.y + o.fy * (PR + BR + 1), BR, H - BR);
      bvx = o.vx;
      bvy = o.vy;
      lastTeam = o.team;
      roll += _h(o.vx, o.vy) * dt / BR;
      return;
    }
    bx += bvx * dt;
    by += bvy * dt;
    final f = m.exp(-0.9 * dt);
    bvx *= f;
    bvy *= f;
    var sp = _h(bvx, bvy);
    if (sp < 5) {
      bvx = bvy = 0;
      sp = 0;
    }
    roll += sp * dt / BR;
    if (by < BR) {
      by = BR;
      bvy = -bvy * 0.7;
    }
    if (by > H - BR) {
      by = H - BR;
      bvy = -bvy * 0.7;
    }
    final inMouth = (by - H / 2).abs() < GH;
    if (bx < BR && !inMouth) {
      bx = BR;
      bvx = -bvx * 0.7;
    }
    if (bx > W - BR && !inMouth) {
      bx = W - BR;
      bvx = -bvx * 0.7;
    }
    if (bx < -2 && inMouth) {
      goal(1);
      return;
    }
    if (bx > W + 2 && inMouth) {
      goal(0);
      return;
    }
    // تصدي الحراس
    for (final g in [ps[0], ps[5]]) {
      if (g.saveCd > 0 || sp < 150 || g.team == lastTeam) continue;
      if (_d(g.x, g.y, bx, by) < PR + BR + 5) {
        g.saveCd = 0.6;
        final skill = g.team == 1 ? gkSkill : 0.6;
        if (rnd.nextDouble() < skill) {
          owner = g;
          g.hold = 0;
          bvx = bvy = 0;
          lastTeam = g.team;
        } else {
          bvx = -bvx * 0.4 + (rnd.nextDouble() - 0.5) * 120;
          bvy += (rnd.nextDouble() - 0.5) * 220;
          lastTeam = g.team;
        }
        return;
      }
    }
    // التقاط الكرة الحرة
    P? pick;
    var pd = 1e9;
    for (final p in ps) {
      if (p.noPick > 0 || p.stun > 0) continue;
      final d = _d(p.x, p.y, bx, by);
      if (d < PR + BR + 3 && d < pd) {
        pd = d;
        pick = p;
      }
    }
    if (pick != null) {
      if (sp <= 360) {
        owner = pick;
        lastTeam = pick.team;
        pick.hold = 0;
      } else if (pick.team != lastTeam && blockCd <= 0) {
        blockCd = 0.2;
        bvx = -bvx * 0.35 + (rnd.nextDouble() - 0.5) * 80;
        bvy = bvy * 0.5 + (rnd.nextDouble() - 0.5) * 80;
        lastTeam = pick.team;
      }
    }
  }
}

// ---------------- Painter ----------------

class FieldPainter extends CustomPainter {
  final Game g;
  FieldPainter(this.g) : super(repaint: g);

  double _cam(double t, double view, double world, double margin) {
    final lo = view / 2 - margin, hi = world - view / 2 + margin;
    return lo > hi ? world / 2 : cl(t, lo, hi);
  }

  @override
  void paint(Canvas c, Size s) {
    const vh = 440.0;
    final sc = s.height / vh, vw = s.width / sc;
    g.camX += (_cam(g.bx + g.bvx * 0.2, vw, W, 60) - g.camX) * 0.12;
    g.camY += (_cam(g.by + g.bvy * 0.1, vh, H, 40) - g.camY) * 0.12;
    c.save();
    c.scale(sc);
    c.translate(vw / 2 - g.camX, vh / 2 - g.camY);

    c.drawRect(const Rect.fromLTWH(-300, -300, W + 600, H + 600),
        Paint()..color = const Color(0xFF1B5E28));
    final a = Paint()..color = const Color(0xFF2E8B3E);
    final b = Paint()..color = const Color(0xFF2A8238);
    for (var i = 0; i < (W / 75).ceil(); i++) {
      c.drawRect(Rect.fromLTWH(i * 75.0, 0, 75, H), i.isEven ? a : b);
    }
    final line = Paint()
      ..color = Colors.white.withOpacity(.85)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3;
    c.drawRect(const Rect.fromLTWH(0, 0, W, H), line);
    c.drawLine(const Offset(W / 2, 0), const Offset(W / 2, H), line);
    c.drawCircle(const Offset(W / 2, H / 2), 70, line);
    c.drawCircle(const Offset(W / 2, H / 2), 4, Paint()..color = Colors.white);
    c.drawRect(const Rect.fromLTWH(0, H / 2 - 150, 150, 300), line);
    c.drawRect(const Rect.fromLTWH(W - 150, H / 2 - 150, 150, 300), line);
    c.drawRect(const Rect.fromLTWH(0, H / 2 - 80, 55, 160), line);
    c.drawRect(const Rect.fromLTWH(W - 55, H / 2 - 80, 55, 160), line);
    final net = Paint()..color = Colors.white.withOpacity(.14);
    final netLine = Paint()
      ..color = Colors.white70
      ..style = PaintingStyle.stroke
      ..strokeWidth = 3;
    for (final r in const [
      Rect.fromLTWH(-34, H / 2 - GH, 34, GH * 2),
      Rect.fromLTWH(W, H / 2 - GH, 34, GH * 2),
    ]) {
      c.drawRect(r, net);
      c.drawRect(r, netLine);
    }

    // اللاعبون
    final shadow = Paint()..color = Colors.black26;
    final order = [...g.ps]..sort((p, q) => p.y.compareTo(q.y));
    for (final p in order) {
      final base = p.role == 0
          ? GK_COLORS[p.team]
          : teams[p.team == 0 ? g.cfg.me : g.cfg.opp].color;
      c.drawOval(
          Rect.fromCenter(
              center: Offset(p.x + 3, p.y + 6),
              width: PR * 2,
              height: PR * 1.2),
          shadow);
      c.drawCircle(Offset(p.x, p.y), PR, Paint()..color = base);
      c.drawCircle(
          Offset(p.x, p.y),
          PR,
          Paint()
            ..color = Color.lerp(base, Colors.black, .5)!
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.5);
      c.drawCircle(Offset(p.x + p.fx * PR * .55, p.y + p.fy * PR * .55), 4.2,
          Paint()..color = const Color(0xFFFFCC99));
    }

    // الكرة
    c.drawOval(
        Rect.fromCenter(
            center: Offset(g.bx + 2, g.by + 4), width: BR * 2, height: BR),
        shadow);
    c.drawCircle(Offset(g.bx, g.by), BR, Paint()..color = Colors.white);
    final dark = Paint()..color = Colors.black87;
    for (var k = 0; k < 3; k++) {
      final ang = g.roll + k * 2.094;
      c.drawCircle(
          Offset(g.bx + m.cos(ang) * BR * .5, g.by + m.sin(ang) * BR * .5),
          2.2,
          dark);
    }

    // مؤشر اللاعب المتحكَّم به
    final cp = g.ctrl;
    if (cp != null && g.state != 3) {
      c.drawCircle(
          Offset(cp.x, cp.y),
          PR + 5,
          Paint()
            ..color = Colors.yellowAccent
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2.5);
      final path = Path()
        ..moveTo(cp.x, cp.y - PR - 8)
        ..lineTo(cp.x - 7, cp.y - PR - 20)
        ..lineTo(cp.x + 7, cp.y - PR - 20)
        ..close();
      c.drawPath(path, Paint()..color = Colors.yellowAccent);
    }
    c.restore();
  }

  @override
  bool shouldRepaint(covariant FieldPainter old) => false;
}

// ---------------- App ----------------

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setPreferredOrientations(
      [DeviceOrientation.landscapeLeft, DeviceOrientation.landscapeRight]);
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  runApp(const App());
}

class App extends StatelessWidget {
  const App({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'نجوم الملعب',
        debugShowCheckedModeBanner: false,
        locale: const Locale('ar'),
        supportedLocales: const [Locale('ar')],
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        theme: ThemeData(
          useMaterial3: true,
          colorScheme: ColorScheme.fromSeed(
              seedColor: const Color(0xFF2E8B3E), brightness: Brightness.dark),
        ),
        home: const Menu(),
      );
}

class Menu extends StatefulWidget {
  const Menu({super.key});
  @override
  State<Menu> createState() => _MenuState();
}

class _MenuState extends State<Menu> {
  int me = 0, opp = 1, diff = 1, mins = 3;

  Widget sec(String t, Widget w) => Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(t, style: const TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 6),
          w,
        ]),
      );

  Widget teamChips(int sel, ValueChanged<int> on) => Wrap(
        spacing: 8,
        runSpacing: 6,
        children: [
          for (var i = 0; i < teams.length; i++)
            ChoiceChip(
              avatar: CircleAvatar(backgroundColor: teams[i].color, radius: 8),
              label: Text(teams[i].name),
              selected: sel == i,
              onSelected: (_) => on(i),
            ),
        ],
      );

  Widget chips(List<String> labels, int sel, ValueChanged<int> on) => Wrap(
        spacing: 8,
        children: [
          for (var i = 0; i < labels.length; i++)
            ChoiceChip(
                label: Text(labels[i]),
                selected: sel == i,
                onSelected: (_) => on(i)),
        ],
      );

  @override
  Widget build(BuildContext context) => Scaffold(
        body: Container(
          decoration: const BoxDecoration(
            gradient: LinearGradient(
              colors: [Color(0xFF0B1F12), Color(0xFF14532D)],
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
            ),
          ),
          child: SafeArea(
            child: Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(20),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 640),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Center(
                        child: Text('⚽ نجوم الملعب',
                            style: TextStyle(
                                fontSize: 30, fontWeight: FontWeight.bold)),
                      ),
                      const SizedBox(height: 16),
                      sec('فريقك', teamChips(me, (i) {
                        setState(() {
                          me = i;
                          if (opp == me) opp = (me + 1) % teams.length;
                        });
                      })),
                      sec('الخصم', teamChips(opp, (i) {
                        setState(() {
                          opp = i;
                          if (me == opp) me = (opp + 1) % teams.length;
                        });
                      })),
                      sec('المستوى',
                          chips(['سهل', 'متوسط', 'صعب'], diff,
                              (i) => setState(() => diff = i))),
                      sec(
                          'مدة المباراة',
                          chips(['دقيقتان', '3 دقائق', '5 دقائق'],
                              const [2, 3, 5].indexOf(mins),
                              (i) => setState(() => mins = const [2, 3, 5][i]))),
                      const Text(
                        'التحكم: العصا يسارًا للحركة — تسديد (اضغط مطولًا لقوة أكبر) — تمرير (أو اعتراض عند الدفاع) — سرعة — تبديل اللاعب.',
                        style: TextStyle(color: Colors.white70, fontSize: 12),
                      ),
                      const SizedBox(height: 16),
                      SizedBox(
                        width: double.infinity,
                        height: 52,
                        child: FilledButton.icon(
                          icon: const Icon(Icons.play_arrow),
                          label: const Text('ابدأ المباراة',
                              style: TextStyle(fontSize: 18)),
                          onPressed: () => Navigator.push(
                            context,
                            MaterialPageRoute(
                                builder: (_) =>
                                    GameScreen(Cfg(me, opp, diff, mins))),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
}

// ---------------- Game screen ----------------

class GameScreen extends StatefulWidget {
  final Cfg cfg;
  const GameScreen(this.cfg, {super.key});
  @override
  State<GameScreen> createState() => _GameScreenState();
}

class _GameScreenState extends State<GameScreen>
    with SingleTickerProviderStateMixin {
  late final Game g = Game(widget.cfg);
  late final Ticker ticker;
  Duration last = Duration.zero;

  @override
  void initState() {
    super.initState();
    ticker = createTicker((d) {
      final dt = cl((d - last).inMicroseconds / 1e6, 0, 0.033);
      last = d;
      g.update(dt);
    });
    ticker.start();
  }

  @override
  void dispose() {
    ticker.dispose();
    super.dispose();
  }

  Widget scoreboard() {
    final me = teams[widget.cfg.me], op = teams[widget.cfg.opp];
    final min = cl(g.elapsed / g.duration * 90, 0, 90).floor();
    Widget dot(Color c) => Container(
        width: 12,
        height: 12,
        decoration: BoxDecoration(color: c, shape: BoxShape.circle));
    return Align(
      alignment: Alignment.topCenter,
      child: Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
            decoration: BoxDecoration(
                color: Colors.black54, borderRadius: BorderRadius.circular(20)),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              dot(me.color),
              const SizedBox(width: 6),
              Text(me.name, style: const TextStyle(fontWeight: FontWeight.bold)),
              const SizedBox(width: 10),
              Text('${g.score[0]} - ${g.score[1]}',
                  style: const TextStyle(
                      fontSize: 20, fontWeight: FontWeight.bold)),
              const SizedBox(width: 10),
              Text(op.name, style: const TextStyle(fontWeight: FontWeight.bold)),
              const SizedBox(width: 6),
              dot(op.color),
              const SizedBox(width: 14),
              Text("$min'", style: const TextStyle(color: Colors.amber)),
            ]),
          ),
        ),
      ),
    );
  }

  Widget card(String title, String sub, List<Widget> actions) => Center(
        child: Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
              color: const Color(0xEE0B1020),
              borderRadius: BorderRadius.circular(16)),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(title,
                style:
                    const TextStyle(fontSize: 26, fontWeight: FontWeight.bold)),
            if (sub.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(sub, style: const TextStyle(fontSize: 18)),
            ],
            const SizedBox(height: 16),
            Row(mainAxisSize: MainAxisSize.min, children: actions),
          ]),
        ),
      );

  Widget overlays() {
    final sub = '${teams[widget.cfg.me].name} ${g.score[0]} - ${g.score[1]} '
        '${teams[widget.cfg.opp].name}';
    return Stack(children: [
      scoreboard(),
      Positioned(
        top: 8,
        right: 8,
        child: IconButton.filledTonal(
          icon: const Icon(Icons.pause),
          onPressed: () {
            g.paused = true;
            g.charging = false;
            g.hud.ping();
          },
        ),
      ),
      if (g.banner.isNotEmpty && g.state != 3)
        Center(
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 10),
            decoration: BoxDecoration(
                color: Colors.black54, borderRadius: BorderRadius.circular(16)),
            child: Text(g.banner,
                style: const TextStyle(
                    fontSize: 32,
                    fontWeight: FontWeight.bold,
                    color: Colors.amber)),
          ),
        ),
      if (g.state == 3)
        card(
          g.score[0] > g.score[1]
              ? '🏆 فزت!'
              : g.score[0] < g.score[1]
                  ? 'خسرت'
                  : 'تعادل',
          sub,
          [
            FilledButton(
              onPressed: () => Navigator.pushReplacement(context,
                  MaterialPageRoute(builder: (_) => GameScreen(widget.cfg))),
              child: const Text('إعادة المباراة'),
            ),
            const SizedBox(width: 12),
            OutlinedButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('القائمة')),
          ],
        )
      else if (g.paused)
        card('إيقاف مؤقت', sub, [
          FilledButton(
            onPressed: () {
              g.paused = false;
              g.hud.ping();
            },
            child: const Text('استئناف'),
          ),
          const SizedBox(width: 12),
          OutlinedButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('إنهاء المباراة')),
        ]),
    ]);
  }

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: const Color(0xFF1B5E28),
        body: Stack(children: [
          Positioned.fill(
            child: RepaintBoundary(
              child: CustomPaint(painter: FieldPainter(g)),
            ),
          ),
          Positioned.fill(
            child: ListenableBuilder(
                listenable: g.hud, builder: (_, __) => overlays()),
          ),
          Positioned(
            left: 24,
            bottom: 16,
            child: Joystick((x, y) {
              g.mx = x;
              g.my = y;
            }),
          ),
          Positioned(
            right: 28,
            bottom: 24,
            child: ListenableBuilder(
              listenable: g,
              builder: (_, __) => GBtn(
                label: 'تسديد',
                icon: Icons.sports_soccer,
                size: 86,
                color: Colors.red,
                ring: g.charging ? cl(g.charge / 0.9, 0, 1) : 0,
                down: () {
                  g.charging = true;
                  g.charge = 0;
                },
                up: g.shootRelease,
              ),
            ),
          ),
          Positioned(
            right: 128,
            bottom: 36,
            child: ListenableBuilder(
              listenable: g,
              builder: (_, __) => GBtn(
                label: g.userHasBall ? 'تمرير' : 'اعتراض',
                icon: g.userHasBall ? Icons.swap_horiz : Icons.back_hand,
                size: 70,
                color: Colors.blue,
                down: () => g.passReq = true,
              ),
            ),
          ),
          Positioned(
            right: 40,
            bottom: 122,
            child: GBtn(
              label: 'سرعة',
              icon: Icons.bolt,
              size: 62,
              color: Colors.orange,
              down: () => g.sprint = true,
              up: () => g.sprint = false,
            ),
          ),
          Positioned(
            right: 124,
            bottom: 116,
            child: GBtn(
              label: 'تبديل',
              icon: Icons.published_with_changes,
              size: 54,
              color: Colors.teal,
              down: () => g.switchReq = true,
            ),
          ),
        ]),
      );
}

// ---------------- Controls ----------------

class Joystick extends StatefulWidget {
  final void Function(double, double) onChanged;
  const Joystick(this.onChanged, {super.key});
  @override
  State<Joystick> createState() => _JoystickState();
}

class _JoystickState extends State<Joystick> {
  static const size = 170.0, r = 52.0;
  Offset knob = Offset.zero;
  int? pid;

  void upd(Offset local) {
    var v = local - const Offset(size / 2, size / 2);
    if (v.distance > r) v = v / v.distance * r;
    setState(() => knob = v);
    widget.onChanged(v.dx / r, v.dy / r);
  }

  void end(int p) {
    if (p != pid) return;
    pid = null;
    setState(() => knob = Offset.zero);
    widget.onChanged(0, 0);
  }

  @override
  Widget build(BuildContext context) => Listener(
        onPointerDown: (e) {
          pid ??= e.pointer;
          if (e.pointer == pid) upd(e.localPosition);
        },
        onPointerMove: (e) {
          if (e.pointer == pid) upd(e.localPosition);
        },
        onPointerUp: (e) => end(e.pointer),
        onPointerCancel: (e) => end(e.pointer),
        child: SizedBox(
          width: size,
          height: size,
          child: Stack(alignment: Alignment.center, children: [
            Container(
              width: r * 2 + 20,
              height: r * 2 + 20,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Colors.white.withOpacity(.12),
                border: Border.all(color: Colors.white38, width: 2),
              ),
            ),
            Transform.translate(
              offset: knob,
              child: Container(
                width: 60,
                height: 60,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: Colors.white.withOpacity(.55),
                ),
              ),
            ),
          ]),
        ),
      );
}

class GBtn extends StatefulWidget {
  final String label;
  final IconData icon;
  final double size, ring;
  final Color color;
  final VoidCallback down;
  final VoidCallback? up;
  const GBtn({
    super.key,
    required this.label,
    required this.icon,
    required this.size,
    required this.color,
    required this.down,
    this.up,
    this.ring = 0,
  });
  @override
  State<GBtn> createState() => _GBtnState();
}

class _GBtnState extends State<GBtn> {
  bool pressed = false;
  void release() {
    if (!pressed) return;
    setState(() => pressed = false);
    widget.up?.call();
  }

  @override
  Widget build(BuildContext context) => Listener(
        onPointerDown: (_) {
          setState(() => pressed = true);
          widget.down();
        },
        onPointerUp: (_) => release(),
        onPointerCancel: (_) => release(),
        child: SizedBox(
          width: widget.size + 8,
          height: widget.size + 8,
          child: Stack(alignment: Alignment.center, children: [
            if (widget.ring > 0)
              SizedBox(
                width: widget.size + 8,
                height: widget.size + 8,
                child: CircularProgressIndicator(
                    value: widget.ring,
                    strokeWidth: 5,
                    color: Colors.yellowAccent),
              ),
            Container(
              width: widget.size,
              height: widget.size,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: widget.color.withOpacity(pressed ? .95 : .6),
                border: Border.all(color: Colors.white70, width: 2),
              ),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(widget.icon, size: widget.size * .38),
                  Text(widget.label,
                      style: TextStyle(
                          fontSize: widget.size * .17,
                          fontWeight: FontWeight.bold)),
                ],
              ),
            ),
          ]),
        ),
      );
}

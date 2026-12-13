#!/usr/bin/env python3
"""
GPS positioning from first principles: trilateration + relativistic clock drift.

Two experiments:
  1. Solve for a receiver position (Sleman, Yogyakarta) from simulated
     satellite pseudoranges using Gauss-Newton least squares.
  2. Compute how fast GPS satellite clocks drift from ground clocks due to
     special relativity (velocity) and general relativity (gravity), and
     the ranging error that would accumulate without correction.

Pure standard library. Run:  python3 gps_trilateration.py
"""
import math
import random

C = 299_792_458.0            # speed of light, m/s
EARTH_R = 6_371_000.0        # mean Earth radius, m
GPS_ALT = 20_200_000.0       # GPS orbital altitude, m
GPS_V = 3_870.0              # GPS orbital velocity, m/s
GM = 3.986004418e14          # Earth gravitational parameter, m^3/s^2


def llh_to_ecef(lat_deg, lon_deg, alt_m):
    """Geodetic (spherical-Earth approximation) -> ECEF coordinates."""
    lat, lon = math.radians(lat_deg), math.radians(lon_deg)
    r = EARTH_R + alt_m
    return (r * math.cos(lat) * math.cos(lon),
            r * math.cos(lat) * math.sin(lon),
            r * math.sin(lat))


def solve_position(sats, pseudoranges, guess=(0.0, 0.0, 0.0, 0.0), iters=20):
    """Gauss-Newton least squares for (x, y, z, clock_bias_m)."""
    x, y, z, b = guess
    for _ in range(iters):
        # Build normal equations J^T J d = J^T r  (4 unknowns)
        ata = [[0.0] * 4 for _ in range(4)]
        atb = [0.0] * 4
        for (sx, sy, sz), rho in zip(sats, pseudoranges):
            dx, dy, dz = x - sx, y - sy, z - sz
            dist = math.sqrt(dx * dx + dy * dy + dz * dz)
            resid = rho - (dist + b)
            row = [dx / dist, dy / dist, dz / dist, 1.0]
            for i in range(4):
                atb[i] += row[i] * resid
                for j in range(4):
                    ata[i][j] += row[i] * row[j]
        d = solve_linear(ata, atb)
        x, y, z, b = x + d[0], y + d[1], z + d[2], b + d[3]
        if math.sqrt(d[0]**2 + d[1]**2 + d[2]**2) < 1e-6:
            break
    return x, y, z, b


def solve_linear(a, b):
    """Gaussian elimination with partial pivoting (small dense systems)."""
    n = len(b)
    m = [row[:] + [b[i]] for i, row in enumerate(a)]
    for col in range(n):
        piv = max(range(col, n), key=lambda r: abs(m[r][col]))
        m[col], m[piv] = m[piv], m[col]
        for r in range(col + 1, n):
            f = m[r][col] / m[col][col]
            for c in range(col, n + 1):
                m[r][c] -= f * m[col][c]
    x = [0.0] * n
    for i in range(n - 1, -1, -1):
        x[i] = (m[i][n] - sum(m[i][j] * x[j] for j in range(i + 1, n))) / m[i][i]
    return x


def experiment_1():
    print("=" * 68)
    print("EXPERIMENT 1 — Trilateration: where am I?")
    print("=" * 68)
    true_pos = llh_to_ecef(-7.716, 110.355, 200.0)   # Sleman, Yogyakarta
    clock_bias_m = 12_345.0                            # cheap receiver clock
    # Five satellites spread over the sky (azimuth/elevation -> ECEF approx)
    sats = []
    for az, el in [(20, 65), (110, 40), (200, 55), (290, 35), (340, 75)]:
        lat = -7.716 + (90 - el) * math.cos(math.radians(az)) * 0.6
        lon = 110.355 + (90 - el) * math.sin(math.radians(az)) * 0.6
        sats.append(llh_to_ecef(lat, lon, GPS_ALT))
    random.seed(42)
    pseudoranges = []
    for s in sats:
        dist = math.dist(true_pos, s)
        noise = random.gauss(0, 1.5)                   # 1.5 m ranging noise
        pseudoranges.append(dist + clock_bias_m + noise)
        print(f"  satellite range {dist/1000:10.1f} km   "
              f"signal travel time {dist/C*1000:6.2f} ms")
    x, y, z, b = solve_position(sats, pseudoranges)
    err = math.dist((x, y, z), true_pos)
    print(f"\n  recovered position error : {err:.2f} m")
    print(f"  recovered clock bias     : {b:,.1f} m  (true {clock_bias_m:,.0f} m)")
    print(f"  -> the 4th satellite is what lets us solve for time itself.")


def experiment_2():
    print()
    print("=" * 68)
    print("EXPERIMENT 2 — Why GPS needs Einstein")
    print("=" * 68)
    day = 86_400.0
    # Special relativity: moving clocks tick slower  dt/t = -v^2 / (2c^2)
    sr = -GPS_V**2 / (2 * C**2) * day
    # General relativity: weaker gravity -> clocks tick faster
    # dt/t = GM/c^2 * (1/R_earth - 1/R_orbit)
    gr = GM / C**2 * (1 / EARTH_R - 1 / (EARTH_R + GPS_ALT)) * day
    net = sr + gr
    print(f"  special relativity (velocity {GPS_V} m/s) : {sr*1e6:+7.2f} us/day")
    print(f"  general relativity (weaker gravity)      : {gr*1e6:+7.2f} us/day")
    print(f"  net satellite clock drift                : {net*1e6:+7.2f} us/day")
    print(f"  ranging error if uncorrected (c x drift) : {C*net/1000:7.2f} km/day")
    print(f"  -> satellite clocks are pre-offset by {-net*1e6:.1f} us/day")
    print(f"     before launch so they tick at the ground rate in orbit.")


if __name__ == "__main__":
    experiment_1()
    experiment_2()

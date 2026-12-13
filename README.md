# Why GPS Needs Einstein: Trilateration, Atomic Clocks, and Relativistic Correction

![Domain](https://img.shields.io/badge/domain-STEAM%20research-blue)
![Fields](https://img.shields.io/badge/physics%20%7C%20mathematics%20%7C%20engineering%20%7C%20computer%20science-informational)
![Code](https://img.shields.io/badge/code-Python%203%20(stdlib%20only)-green)
![Status](https://img.shields.io/badge/status-reproducible%20simulation-brightgreen)

## TL;DR

Your phone finds its position by timing radio signals from satellites 20,000 km away. That only works if the clocks agree to within nanoseconds — and they wouldn't, because **time itself runs at a different rate in orbit**. Satellite clocks gain **+38.5 microseconds per day** relative to ground clocks (general relativity wins over special relativity). Left uncorrected, GPS positions would drift by **~11.5 km per day**. This repository reproduces both halves of the system from first principles: a working trilateration solver, and the relativistic drift calculation, in ~150 lines of dependency-free Python.

## Research question

> How does a GPS receiver determine its position from satellite signals, and why would the system fail within a day if Einstein's relativity were ignored?

## Background — the idea in plain words

Imagine standing in a field while friends at known locations shout "now!" at agreed moments. If you know how fast sound travels and you measure when each shout reaches you, each delay tells you your distance from that friend. One distance puts you on a circle; two circles intersect at two points; three pin you down. GPS is exactly this, with three upgrades:

1. **The shout is a radio signal** travelling at the speed of light (299,792,458 m/s), so a timing error of just 1 microsecond is a distance error of 300 metres.
2. **The friends are satellites** orbiting at 20,200 km altitude, moving at 3.87 km/s, each carrying atomic clocks.
3. **Your own watch is terrible.** A phone clock is nowhere near accurate enough, so the receiver treats its own clock error as a fourth unknown — which is why GPS needs **four** satellites, not three: three for position (x, y, z), one for time itself.

The twist: the satellites' atomic clocks do not tick at the same rate as clocks on the ground. Their speed makes them tick *slower* (special relativity), but the weaker gravity at orbital altitude makes them tick *faster* (general relativity). The two effects don't cancel — and the leftover drift is large enough to break the system.

## Method

Two numerical experiments, implemented in [`gps_trilateration.py`](gps_trilateration.py) using only the Python standard library:

**Experiment 1 — Trilateration.** Five satellites are placed over Sleman, Yogyakarta (receiver at −7.716°, 110.355°). Pseudoranges are simulated from true geometric ranges plus a deliberate receiver clock bias of 12,345 m and Gaussian ranging noise (σ = 1.5 m). Position and clock bias are recovered with **Gauss–Newton least squares** — the same estimator family real receivers use — starting from the Earth's centre as the initial guess.

**Experiment 2 — Relativistic drift.** The fractional frequency shifts are computed from the standard first-order formulas:

- Special relativity: Δt/t = −v²/(2c²)
- General relativity: Δt/t = (GM/c²) · (1/R⊕ − 1/R_orbit)

and converted to a daily ranging error via Δrange = c · Δt.

## Results

### Experiment 1 — position recovery

| Satellite range | Signal travel time |
|---|---|
| 20,483 km | 68.32 ms |
| 21,244 km | 70.86 ms |
| 20,743 km | 69.19 ms |
| 21,504 km | 71.73 ms |
| 20,303 km | 67.72 ms |

- **Recovered position error: 3.58 m** (with 1.5 m noise on every range)
- **Recovered clock bias: 12,348 m** vs. true 12,345 m — the solver finds the receiver's clock error to within 3 m (≈10 ns) without ever being told it.

### Experiment 2 — clock drift

| Effect | Drift |
|---|---|
| Special relativity (orbital velocity 3.87 km/s) | **−7.20 µs/day** |
| General relativity (weaker gravity at 20,200 km) | **+45.72 µs/day** |
| **Net** | **+38.53 µs/day** |
| Ranging error if uncorrected | **11.55 km/day** |

These figures match the published values (Ashby, 2003: −7.2, +45.9, net ≈ +38.7 µs/day) to within rounding of the orbital parameters used.

## How the real system handles it

Engineers don't fix this in your phone — they fix it **before launch**. Each satellite clock's frequency is deliberately offset by about **−38.5 µs/day** on the ground, so that once in orbit, relativity speeds it up to exactly the intended rate. Ground control stations then monitor the constellation continuously and upload small residual corrections, which receivers apply as part of the navigation message. Relativity is not an academic footnote in GPS; it is a line item in the engineering budget.

## Architecture

![System diagram](architecture.svg)

The diagram shows the four segments of the solution: the satellite constellation broadcasting timing signals, the propagation delay that encodes distance, the receiver solving four unknowns (x, y, z, clock bias), and the relativistic correction applied to the satellite clocks.

## Run it yourself

```bash
python3 gps_trilateration.py
```

No dependencies. Change the receiver coordinates, the noise level, or the satellite geometry at the top of `experiment_1()` and watch the recovered error respond — poor satellite geometry (all satellites clustered in one part of the sky) degrades the fix even with perfect clocks, an effect engineers call **dilution of precision (DOP)**.

## Limitations

- Spherical-Earth approximation; real receivers use the WGS-84 ellipsoid and ECEF/ENU frame conversions.
- Simulated pseudoranges omit ionospheric/tropospheric delay, multipath, satellite clock residuals, and Earth-rotation (Sagnac) correction during signal transit.
- First-order relativistic formulas; operational systems also model orbital eccentricity (periodic relativistic term) and Shapiro delay.
- Satellite positions are synthetic; production solvers ingest broadcast ephemerides.

## References

1. Ashby, N. (2003). "Relativity in the Global Positioning System." *Living Reviews in Relativity*, 6, 1.
2. Kaplan, E. D., & Hegarty, C. J. (2017). *Understanding GPS/GNSS: Principles and Applications* (3rd ed.). Artech House.
3. Misra, P., & Enge, P. (2011). *Global Positioning System: Signals, Measurements, and Performance* (2nd ed.). Ganga-Jamuna Press.
4. Einstein, A. (1905). "Zur Elektrodynamik bewegter Körper." *Annalen der Physik*, 17, 891–921.
5. Einstein, A. (1916). "Die Grundlage der allgemeinen Relativitätstheorie." *Annalen der Physik*, 49, 769–822.

---

*Part of a daily research-portfolio series across computer science and STEAM: one question, one reproducible experiment, engineer-grade write-up.*

# OMSI Realistic AI 1.0.1

**Minimum supported openOMSI version: 0.3.64.**

OMSI Realistic AI analyses AI traffic, estimates risk and traffic flow, and presents advisory information. The Golf 2 shadow controller calculates hypothetical outputs for comparison only.

## Safety boundary

- This release contains no actuator-write or restore path. It does not call `omsi.set_other_var`.
- AI vehicle variables are inspected read-only through `omsi.other_var`.
- Shadow output is advisory telemetry only; it is never applied to a vehicle.
- The player vehicle is analysed for driver-facing warnings, never selected as an AI control target.
- F9 captures a read-only diagnostic sample. F10, F11 and F12 actuator controls have been removed.
- The plugin does not launch external programs or send telemetry over the network. `omsi.log` entries are written to the local openOMSI `game.log`.

## Telemetry

The plugin keeps a rolling in-memory buffer of up to 240 samples per recorder. It emits telemetry log lines at most once per second per recorder.

- **Player telemetry** (`[Realistic AI player telemetry]`): player speed (km/h), acceleration (km/h/s), lead vehicle ID, API lead distance (m), lead speed, headway, time-to-collision, risk and reason, and raw/smoothed advisory target speeds.
- **AI vehicle telemetry** (`[Realistic AI auto telemetry]`): selected VW Golf 2 AI vehicle ID, speed, acceleration, read-only throttle/brake/brakeforce and raw script-variable readings, lead ID, waiting state, and hypothetical shadow target/throttle/brake, differences and reason.
- **F9 diagnostic**: a one-off on-screen read-only snapshot of Throttle, Brake, Velocity, AI_Engine, AI_Motor, Brakeforce and M_Wheel when available.

The analysis update is scheduled at a nominal 0.5-second interval. Log emission is throttled to one second; the in-memory sample buffers are bounded and are not uploaded or transmitted.

## Runtime validation on openOMSI 0.3.64

A maintainer/player with OMSI 2 content installed should perform this smoke test on openOMSI **0.3.64**:

1. Install the plugin and start a map with AI traffic.
2. Confirm `[Realistic AI] v1.0.1 loaded` appears in the local `game.log` and the dashboard opens.
3. Confirm traffic counts, player risk and lead information update while driving.
4. Press F9 near a VW Golf 2 AI vehicle; confirm the diagnostic reports a read-only sample.
5. Confirm the Golf 2 shadow status and telemetry appear without changing the AI vehicle's native behaviour.
6. Confirm the player vehicle remains under native game control.
7. Search the plugin source for `omsi.set_other_var`; there must be no matches. Confirm no F10/F11/F12 actuator controls are registered.
8. Check `game.log` for Lua errors during a representative drive.

**Runtime test status: not yet executed in this commit.** Static Lua compilation and catalog validation do not replace this in-game test. Record the test result and environment before requesting final catalog approval.

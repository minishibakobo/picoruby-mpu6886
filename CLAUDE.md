# picoruby-mpu6886

A PicoRuby gem in pure Ruby, close to upstream's `picoruby-aht25`. Do not add a C extension.

## Public API

The
[mrubygirls Atom Matrix guide](https://mrubygirls.github.io/guides/esp32/atom_matrix/sensor_g_accel)
publicly references this gem. Keep this surface as it is:

- `MPU6886.new(i2c)`
- `mpu.acceleration` → `{x: Float, y: Float, z: Float}` in G
- `mpu.gyroscope`, `mpu.temperature`, `mpu.read_all` (return shapes)
- All `ACCEL_RANGE_*` / `GYRO_RANGE_*` constants

The tests guard these shapes.

## PicoRuby compatibility

- Keep these out of `mrblib/`, so that the code also runs on mruby/c: `defined?` (use
  `Object.const_defined?(:Sym)`), `Hash#fetch`, `String#reverse`, `String#rjust`, inline `rescue`, `proc`,
  `lambda`. The tests run on mruby only, so they do not catch these.

`sleep_ms` is the cooperative-yield delay (`mrubyc/src/rrt0.c`). Use it
freely — it allows other tasks to run during the wait. Do not swap it for
`Machine.delay_ms`; both behave the same with respect to task switching.

## Background sampler

- Start a Task as `start_sampling` does: `Task.create` with a compiled script on mruby/c, which does not pass a block
  to `Task.new`, and `Task.new { ... }` on mruby.
- Do not call `Machine.uptime_us` from a background Task. On mruby/c it silently kills the Task.
- Keep `Task.pass` in `_run_sampler_loop`. On mruby/c, `sleep_ms` alone does not give the main Task room to run.

## Checks

`picorake test` or `rake test` runs `test/` on the PicoRuby VM of `pico.lock`. Run it after a change to `mrblib/`
or `test/`. `pico lock` writes `pico.lock`; do not edit it by hand.

The tests run on mruby with a fake I2C bus. After a change to `start_sampling`, `tick` or the register access, the
README examples (`acceleration`, `start_sampling`) also need a run on an ATOM Matrix, for a real sensor and mruby/c.
Building, flashing and monitoring a board (`rake build` / `rake flash` / `rake monitor`) is done by the user, not by
Claude Code.

## Git

- Conventional Commits: `feat` / `fix` / `docs` / `test` / `refactor` / `chore`.
- Imperative mood, English only.
- RED, GREEN and REFACTOR are independent commits.

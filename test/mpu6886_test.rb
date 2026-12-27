require "test_helper"

module Kernel
  def sleep_ms(_ms); end
end

class HarnessTest < Picotest::Test
  def test_fake_i2c_records_writes
    i2c = FakeI2C.new
    i2c.write(0x68, 0x6B, 0x00)
    assert_equal 1, i2c.writes.size
    assert_equal 0x68, i2c.writes.first[:addr]
  end

  def test_fake_i2c_serves_queued_reads
    i2c = FakeI2C.new
    i2c.queue_read("\x19".b)
    bytes = i2c.read(0x68, 1, 0x75)
    assert_equal "\x19", bytes.b
    assert_equal 1, i2c.reads.size
  end
end

class MPU6886InitSamplerStateTest < Picotest::Test
  def setup
    @i2c = FakeI2C.new
    # WHO_AM_I returns CHIP_ID 0x19
    @i2c.queue_read("\x19".b)
    @mpu = MPU6886.new(@i2c)
  end

  def test_latest_is_nil_after_init
    assert_nil @mpu.instance_variable_get(:@latest)
  end

  def test_latest_at_ms_is_zero_after_init
    assert_equal 0, @mpu.instance_variable_get(:@latest_at_ms)
  end

  def test_default_sampler_interval_ms_is_20
    assert_equal 20, @mpu.instance_variable_get(:@sampler_interval_ms)
  end

  def test_sampler_task_is_nil_after_init
    assert_nil @mpu.instance_variable_get(:@sampler_task)
  end

  def test_sampler_running_is_false_after_init
    assert_equal false, @mpu.instance_variable_get(:@sampler_running)
  end
end

class MPU6886SnapshotTest < Picotest::Test
  def setup
    @i2c = FakeI2C.new
    @i2c.queue_read("\x19".b)            # WHO_AM_I
    @mpu = MPU6886.new(@i2c)
    @i2c.writes.clear
    @i2c.reads.clear
  end

  def test_snapshot_issues_one_14_byte_read_at_accel_xout_h
    # 14-byte canned payload: ax=1g, ay=0, az=0, temp=0, gx=0, gy=0, gz=0
    # ACCEL_RANGE_2G scale = 16384 -> 1g = 0x4000 = 16384
    payload = [
      0x40, 0x00,   # ax = 16384  -> 1.0g
      0x00, 0x00,   # ay = 0
      0x00, 0x00,   # az = 0
      0x00, 0x00,   # temp_raw = 0 -> 25.0 C
      0x00, 0x00,   # gx = 0
      0x00, 0x00,   # gy = 0
      0x00, 0x00,   # gz = 0
    ].pack("C*")
    @i2c.queue_read(payload)

    snap = @mpu.snapshot

    assert_equal 1, @i2c.reads.size
    r = @i2c.reads.first
    assert_equal 0x68,  r[:addr]
    assert_equal 14,    r[:length]
    assert_equal 0x3B,  r[:reg]

    assert_in_delta 1.0, snap[:accel][:x], 1e-6
    assert_in_delta 0.0, snap[:accel][:y], 1e-6
    assert_in_delta 0.0, snap[:accel][:z], 1e-6
    assert_in_delta 25.0, snap[:temp], 1e-6
    assert_in_delta 0.0, snap[:gyro][:x], 1e-6
  end

  def test_snapshot_handles_negative_axis_values
    payload = [
      0xC0, 0x00,   # ax = 0xC000 -> -16384 -> -1.0g at +/-2G
      0x00, 0x00, 0x00, 0x00,   # ay, az
      0x00, 0x00,               # temp
      0xFF, 0x80,               # gx = -128 -> -128/131.0 deg/s
      0x00, 0x00, 0x00, 0x00,   # gy, gz
    ].pack("C*")
    @i2c.queue_read(payload)

    snap = @mpu.snapshot

    assert_in_delta(-1.0, snap[:accel][:x], 1e-6)
    assert_in_delta(-128.0 / 131.0, snap[:gyro][:x], 1e-6)
  end
end

class MPU6886ReadAllBurstTest < Picotest::Test
  def setup
    @i2c = FakeI2C.new
    @i2c.queue_read("\x19".b)
    @mpu = MPU6886.new(@i2c)
    @i2c.writes.clear
    @i2c.reads.clear
  end

  def test_read_all_uses_single_14_byte_burst_not_three_reads
    @i2c.queue_read(("\x00".b * 14))

    result = @mpu.read_all

    assert_equal 1, @i2c.reads.size
    assert_equal 14, @i2c.reads.first[:length]
    assert_equal 0x3B, @i2c.reads.first[:reg]

    assert_true result.is_a?(Hash)
    assert_true result[:accel].is_a?(Hash)
    assert result[:accel].key?(:x)
    assert result[:accel].key?(:y)
    assert result[:accel].key?(:z)
    assert_true result[:gyro].is_a?(Hash)
    assert_true result[:temp].is_a?(Float)
  end
end

class MPU6886TickSamplerTest < Picotest::Test
  ZERO14 = ("\x00".b * 14).freeze
  ONEG14 = ([0x40, 0x00] + [0x00] * 12).pack("C*").freeze

  def setup
    @i2c = FakeI2C.new
    @i2c.queue_read("\x19".b)
    @mpu = MPU6886.new(@i2c)
    @i2c.writes.clear
    @i2c.reads.clear
  end

  def test_fresh_is_false_before_first_sample
    assert_equal false, @mpu.fresh?
  end

  def test_latest_accessors_are_nil_before_first_sample
    assert_nil @mpu.latest_snapshot
    assert_nil @mpu.latest_acceleration
    assert_nil @mpu.latest_gyroscope
    assert_nil @mpu.latest_temperature
  end

  def test_first_tick_always_samples
    @i2c.queue_read(ONEG14)
    sampled = @mpu.tick(1000)
    assert_equal true, sampled
    assert_equal true, @mpu.fresh?
    assert_in_delta 1.0, @mpu.latest_acceleration[:x], 1e-6
    assert_equal 1, @i2c.reads.size
  end

  def test_tick_within_interval_is_noop
    @i2c.queue_read(ZERO14)
    assert_equal true, @mpu.tick(1000)            # interval=20ms default; first sample
    assert_equal false, @mpu.tick(1010)           # 10ms elapsed -> skip
    assert_equal 1, @i2c.reads.size
  end

  def test_tick_after_interval_samples_again
    @i2c.queue_read(ZERO14)
    @i2c.queue_read(ONEG14)
    @mpu.tick(1000)
    sampled = @mpu.tick(1025)                     # 25ms elapsed > 20ms default
    assert_equal true, sampled
    assert_equal 2, @i2c.reads.size
    assert_in_delta 1.0, @mpu.latest_acceleration[:x], 1e-6
  end

  def test_configure_sampling_changes_interval
    @mpu.configure_sampling(interval_ms: 100)
    @i2c.queue_read(ZERO14)
    @i2c.queue_read(ZERO14)
    @mpu.tick(0)
    assert_equal false, @mpu.tick(50)
    assert_equal true,  @mpu.tick(150)
  end

  def test_latest_acceleration_returns_cached_hash
    @i2c.queue_read(ONEG14)
    @mpu.tick(1000)
    a = @mpu.latest_acceleration
    g = @mpu.latest_gyroscope
    t = @mpu.latest_temperature
    assert_in_delta 1.0, a[:x], 1e-6
    assert_in_delta 0.0, g[:x], 1e-6
    assert_in_delta 25.0, t, 1e-6
  end
end

class MPU6886NarrowReadTest < Picotest::Test
  def setup
    @i2c = FakeI2C.new
    @i2c.queue_read("\x19".b)
    @mpu = MPU6886.new(@i2c)
    @i2c.writes.clear
    @i2c.reads.clear
  end

  def queue_words(*words)
    @i2c.queue_read(words.map { |w| [(w >> 8) & 0xFF, w & 0xFF] }.flatten.pack("C*"))
  end

  def test_acceleration_reads_6_bytes_and_returns_g
    queue_words(16384, -16384, 8192)
    assert_equal({ x: 1.0, y: -1.0, z: 0.5 }, @mpu.acceleration)
    assert_equal [[0x3B, 6]], @i2c.reads.map { |r| [r[:reg], r[:length]] }
  end

  def test_gyroscope_reads_6_bytes_and_returns_degrees_per_second
    queue_words(131, -262, 0)
    assert_equal({ x: 1.0, y: -2.0, z: 0.0 }, @mpu.gyroscope)
    assert_equal [[0x43, 6]], @i2c.reads.map { |r| [r[:reg], r[:length]] }
  end

  def test_temperature_reads_2_bytes_and_returns_celsius
    queue_words(3268)
    assert_in_delta 35.0, @mpu.temperature, 1e-6
    assert_equal [[0x41, 2]], @i2c.reads.map { |r| [r[:reg], r[:length]] }
  end

  def test_accel_range_sets_the_register_and_the_scale
    { MPU6886::ACCEL_RANGE_2G => 1.0, MPU6886::ACCEL_RANGE_4G => 2.0,
      MPU6886::ACCEL_RANGE_8G => 4.0, MPU6886::ACCEL_RANGE_16G => 8.0 }.each do |range, g|
      @mpu.accel_range = range
      assert_equal [0x1C, range], @i2c.writes.last[:args]
      queue_words(16384, 0, 0)
      assert_equal g, @mpu.acceleration[:x]
    end
  end

  def test_gyro_range_sets_the_register_and_the_scale
    { MPU6886::GYRO_RANGE_250DPS => 131.0, MPU6886::GYRO_RANGE_500DPS => 65.5,
      MPU6886::GYRO_RANGE_1000DPS => 32.8, MPU6886::GYRO_RANGE_2000DPS => 16.4 }.each do |range, lsb|
      @mpu.gyro_range = range
      assert_equal [0x1B, range], @i2c.writes.last[:args]
      queue_words(6560, 0, 0)
      assert_in_delta 6560 / lsb, @mpu.gyroscope[:x], 1e-6
    end
  end

  def test_magnitude_combines_the_axes
    queue_words(16384, 16384, 0)
    assert_in_delta Math.sqrt(2), @mpu.magnitude, 1e-6
  end

  def test_tilt_angles_are_degrees
    queue_words(0, 16384, 16384)
    tilt = @mpu.tilt_angles
    assert_in_delta 45.0, tilt[:pitch], 1e-6
    assert_in_delta 0.0, tilt[:roll], 1e-6
    queue_words(-16384, 0, 0)
    assert_in_delta 90.0, @mpu.tilt_angles[:roll], 1e-6
  end

  def test_motion_is_detected_outside_the_threshold
    2.times { queue_words(0, 0, 16384) }
    assert_equal false, @mpu.motion_detected?
    2.times { queue_words(0, 0, 18841) }
    assert_equal true, @mpu.motion_detected?
    2.times { queue_words(0, 0, 18841) }
    assert_equal false, @mpu.motion_detected?(0.2)
    2.times { queue_words(0, 0, 8192) }
    assert_equal true, @mpu.motion_detected?
  end
end

class MPU6886ErrorTest < Picotest::Test
  def test_a_wrong_chip_id_raises_runtime_error
    i2c = FakeI2C.new
    i2c.queue_read("\x00".b)
    assert_raise(RuntimeError) { MPU6886.new(i2c) }
  end

  def test_an_empty_read_raises_io_error
    i2c = FakeI2C.new
    i2c.queue_read("\x19".b)
    mpu = MPU6886.new(i2c)
    i2c.queue_read("")
    assert_raise(IOError) { mpu.acceleration }
  end

  def test_a_failed_write_raises_io_error
    i2c = FakeI2C.new
    i2c.queue_read("\x19".b)
    mpu = MPU6886.new(i2c)
    i2c.define_singleton_method(:write) { |*_args, **_opts| 0 }
    assert_raise(IOError) { mpu.accel_range = MPU6886::ACCEL_RANGE_2G }
  end
end

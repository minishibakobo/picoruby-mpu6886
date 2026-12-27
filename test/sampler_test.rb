require "test_helper"

class SteadyI2C < FakeI2C
  attr_accessor :accel_x, :steps

  def read(addr, length, reg = nil, **opts)
    super
    return "\x19".b if reg == 0x75
    @steps << :read if @steps
    [@accel_x >> 8, @accel_x & 0xFF].pack("C*") + "\x00".b * (length - 2)
  end
end

class MPU6886SamplerTest < Picotest::Test
  def setup
    @i2c = SteadyI2C.new
    @i2c.accel_x = 0x4000
    @mpu = MPU6886.new(@i2c)
  end

  def teardown
    @mpu.stop_sampling
  end

  def wait_for
    deadline = Machine.uptime_us + 5_000_000
    sleep_ms(1) until yield || Machine.uptime_us > deadline
    yield
  end

  def test_samples_in_the_background_until_stopped
    @mpu.start_sampling(interval_ms: 5)
    assert_true(wait_for { @mpu.fresh? && @mpu.latest_acceleration[:x] == 1.0 })
    @i2c.accel_x = 0x2000
    assert_true(wait_for { @mpu.latest_acceleration[:x] == 0.5 })

    @mpu.stop_sampling
    reads = @i2c.reads.size
    sleep_ms(30)
    assert_equal reads, @i2c.reads.size
  end

  def test_waits_the_interval_between_samples
    steps = @i2c.steps = []
    @mpu.define_singleton_method(:sleep_ms) do |ms|
      steps << ms
      Kernel.sleep_ms(ms)
    end
    @mpu.start_sampling(interval_ms: 50)
    assert_true(wait_for { steps.size >= 3 })
    assert_equal [:read, 50, :read], steps[0, 3]
  end

  def test_start_sampling_twice_returns_the_same_task
    task = @mpu.start_sampling(interval_ms: 5)
    assert_true(task.is_a?(Task))
    assert_true(task.equal?(@mpu.start_sampling(interval_ms: 5)))
  end

  def test_can_start_again_after_stop
    @mpu.start_sampling(interval_ms: 5)
    @mpu.stop_sampling
    @mpu.start_sampling(interval_ms: 5)
    assert_true(wait_for { @mpu.fresh? })
  end

  def test_tick_reads_the_clock_when_no_time_is_given
    @mpu.configure_sampling(interval_ms: 60_000)
    assert_equal true, @mpu.tick
    assert_equal false, @mpu.tick

    @mpu.configure_sampling(interval_ms: 1)
    sampled_at = Machine.uptime_us
    assert_true(wait_for { Machine.uptime_us - sampled_at > 2_000 })
    assert_equal true, @mpu.tick
  end
end

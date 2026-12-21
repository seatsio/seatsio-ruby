class FakeClock
  attr_reader :sleeps
  attr_accessor :on_sleep

  def initialize
    @time = 0.0
    @sleeps = []
    @on_sleep = nil
  end

  def now
    @time
  end

  def sleep(seconds)
    @sleeps << seconds
    @time += seconds
    @on_sleep&.call
  end

  def advance(seconds)
    @time += seconds
  end
end

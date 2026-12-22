class FakeClock
  attr_reader :sleeps
  attr_accessor :on_sleep

  def initialize
    @sleeps = []
    @on_sleep = nil
  end

  def sleep(seconds)
    @sleeps << seconds
    @on_sleep&.call
  end
end

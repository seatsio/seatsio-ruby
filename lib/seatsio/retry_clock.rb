module Seatsio
  class RetryClock
    def sleep(seconds)
      Kernel.sleep(seconds)
    end
  end
end

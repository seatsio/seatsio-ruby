module Seatsio
  module Exception
    class SeatsioException < StandardError
      attr_reader :idempotency_key

      def outcome_is_unknown?
        @outcome_is_unknown == true
      end

      def with_outcome(idempotency_key, outcome_is_unknown)
        @idempotency_key = idempotency_key
        @outcome_is_unknown = outcome_is_unknown
        self
      end
    end

    class RateLimitExceededException < SeatsioException
    end

    class BestAvailableObjectsNotFoundException < SeatsioException
    end

    class NoMorePagesException < SeatsioException
    end

    class NotFoundException < SeatsioException
    end
  end
end

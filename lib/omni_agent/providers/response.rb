module OmniAgent
  module Providers
    class Response
      attr_reader :content, :tool_calls, :raw_response, :raw_request, :generated_messages, :structured_output, :usage

      def initialize(content:, tool_calls: [], raw_response: nil, raw_request: nil, generated_messages: [], usage: nil)
        @content = content
        @tool_calls = tool_calls || []
        @raw_response = raw_response
        @raw_request = raw_request
        @generated_messages = generated_messages || []
        @usage = usage
      end

      def tool_calls?
        @tool_calls.any?
      end

      def answer
        @content
      end

      def with_generated_messages(messages)
        @generated_messages = Array(messages)
        self
      end

      def with_usage(usage)
        @usage = usage
        self
      end

      def with_structured_output(output)
        @structured_output = output
        self
      end
    end
  end
end

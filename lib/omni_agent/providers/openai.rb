# lib/omni_agent/providers/openai.rb
require "json"

module OmniAgent
  module Providers
    class OpenAI < Base
      begin
        require "openai"
      rescue LoadError
        raise OmniAgent::MissingDependencyError,
              "The 'openai' gem is required to use the OpenAI provider. " \
              "Please add `gem 'openai'` to your Gemfile."
      end

      def chat(messages:, tools: [], stream: nil, output_schema: nil, **options)
        validate_messages!(messages, allowed_roles: %i[system user assistant tool])

        messages = messages.map do |msg|
          clean_msg = msg.reject { |_, v| v.nil? }

          # Arrays are OpenAI content parts (text, image_url, file) and pass through.
          if !clean_msg.key?(:tool_calls) && !clean_msg[:content].is_a?(String) && !clean_msg[:content].is_a?(Array)
            clean_msg[:content] = ""
          end

          if clean_msg[:tool_calls].is_a?(Array)
            clean_msg[:tool_calls].each do |tc|
              if tc.dig("function", "arguments").is_a?(Hash) || tc.dig(:function, :arguments).is_a?(Hash)
                func = tc["function"] || tc[:function]
                args_key = func.key?("arguments") ? "arguments" : :arguments
                func[args_key] = func[args_key].to_json
              end
            end
          end

          clean_msg
        end

        openai_tools = tools.map { |tool| format_tool(tool) }

        payload = {
          model: model,
          messages: messages
        }
        payload[:tools] = openai_tools if openai_tools.any?
        payload[:response_format] = format_response_format(output_schema) if output_schema
        payload.merge!(options) if options.any?

        response = if stream
          stream_chat(payload: payload, stream: stream)
        else
          with_retries { client.chat.completions.create(**payload) }
        end

        parse_response(response, payload)
      rescue => e
        raise OmniAgent::Error, "Error during #{provider_label} chat: #{e.message}"
      end

      def embed(texts, model: nil)
        response = with_retries do
          client.embeddings.create(input: texts, model: model || default_embedding_model)
        end

        response.data.map(&:embedding)
      rescue => e
        raise OmniAgent::Error, "Error during #{provider_label} embed: #{e.message}"
      end

      def supports_structured_output?
        true
      end

      protected

      def default_embedding_model
        "text-embedding-3-small"
      end

      def provider_label
        "OpenAI"
      end

      def retryable_error?(error)
        defined?(::OpenAI::Errors) &&
          (error.is_a?(::OpenAI::Errors::RateLimitError) ||
           error.is_a?(::OpenAI::Errors::InternalServerError) ||
           error.is_a?(::OpenAI::Errors::APIConnectionError))
      end

      def client
        @client ||= ::OpenAI::Client.new(api_key: @api_key)
      end

      def default_api_key
        ENV.fetch("OPENAI_ACCESS_TOKEN", nil)
      end

      def default_model
        "gpt-4o-mini"
      end

      private

      def stream_chat(payload:, stream:)
        payload = { stream_options: { include_usage: true } }.merge(payload)
        chat_stream = with_retries { client.chat.completions.stream(**payload) }

        chat_stream.each do |event|
          next unless event.is_a?(::OpenAI::Helpers::Streaming::ChatContentDeltaEvent)

          stream.call(OmniAgent::Streaming::Event.text(event.delta))
        end

        chat_stream.get_final_completion
      end

      def format_tool(tool_class)
        schema = tool_class.json_schema.dup

        schema[:additionalProperties] = false

        {
          type: "function",
          function: {
            name: tool_class.name.split("::").last,
            description: tool_class.description,
            parameters: schema
          }
        }
      end

      def format_response_format(output_schema)
        {
          type: "json_schema",
          json_schema: {
            name: "structured_output",
            schema: output_schema.json_schema,
            strict: output_schema.strict_compatible?
          }
        }
      end

      def parse_response(raw_response, raw_request)
        provider_raw_response = raw_response.respond_to?(:to_h) ? raw_response.to_h : raw_response
        choices = raw_response.respond_to?(:choices) ? raw_response.choices : provider_raw_response["choices"]
        first_choice = choices&.first || {}

        message = first_choice.respond_to?(:message) ? first_choice.message : (first_choice["message"] || {})
        content = message.respond_to?(:content) ? message.content : message["content"]

        raw_tool_calls = message.respond_to?(:tool_calls) ? message.tool_calls : message["tool_calls"]
        raw_tool_calls ||= []

        tool_calls = raw_tool_calls.map do |tc|
          fn = tc.respond_to?(:function) ? tc.function : tc["function"]
          {
            id: tc.respond_to?(:id) ? tc.id : tc["id"],
            name: fn.respond_to?(:name) ? fn.name : fn["name"],
            arguments: JSON.parse((fn.respond_to?(:arguments) ? fn.arguments : fn["arguments"]) || "{}")
          }
        end

        OmniAgent::Providers::Response.new(
          content: content,
          raw_response: provider_raw_response,
          raw_request: raw_request,
          tool_calls: tool_calls,
          usage: parse_usage(raw_response.respond_to?(:usage) ? raw_response.usage : provider_raw_response["usage"])
        )
      end

      def parse_usage(usage)
        return if usage.nil?

        usage = usage.to_h.transform_keys(&:to_sym)
        {
          input_tokens: usage[:prompt_tokens].to_i,
          output_tokens: usage[:completion_tokens].to_i,
          total_tokens: usage[:total_tokens].to_i
        }
      end
    end
  end
end

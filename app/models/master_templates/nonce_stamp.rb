# frozen_string_literal: true

module MasterTemplates
  # Replaces the request CSP nonce in cached skeleton HTML and restores the current request nonce on read.
  class NonceStamp
    PLACEHOLDER = '__RESTRUCTURE_CSP_NONCE_PLACEHOLDER_1660__'

    # @param html [String] rendered template HTML
    # @param nonce [String, nil] the CSP nonce used to render the HTML
    # @return [String] HTML with the nonce replaced by the stable placeholder
    def self.to_placeholder(html, nonce)
      replace(html, nonce, PLACEHOLDER)
    end

    # @param html [String] cached template HTML
    # @param nonce [String, nil] the CSP nonce for the current response
    # @return [String] HTML with placeholder values stamped with the current nonce
    def self.stamp(html, nonce)
      replace(html, PLACEHOLDER, nonce)
    end

    def self.replace(html, value, replacement)
      return html if html.nil? || value.blank? || replacement.blank?

      html.to_s.gsub(value, replacement.to_s)
    end
    private_class_method :replace
  end
end

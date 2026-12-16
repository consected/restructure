# frozen_string_literal: true

module Formatter
  class Substitution
    HtmlRegEx = /<(p|br|div|ul|hr|p .+=.+|br |div .+=.+|ul .+=.+|hr .+=.+)>/
    TagnameRegExString = '[0-9a-zA-Z_.:\-]+'

    # Matches an if block: {{#if tagname}}content{{/if}}
    # Content may include {{else if tagname}} and {{else}} clauses which are parsed iteratively
    # Capture groups: [0] full match, [1] initial tag, [2] full inner content
    IfBlockRegEx = %r{({{#if +(#{TagnameRegExString})}}(.+?){{/if}})}m

    # Boundary regex for splitting {{else if tagname}} clauses within an if block
    ElseIfBoundaryRegEx = /{{else if +(#{TagnameRegExString})}}/

    StartQuote = '["\'‘“]'
    EndQuote = '["\'’”]'
    NotEndQuote = '[^"\'’”]'
    IsOperator = '(.+?)'
    IsConditions = "([0-9a-zA-Z_.:-]+) +#{StartQuote}#{IsOperator}#{EndQuote} +(#{StartQuote}?.+?#{EndQuote}?)"

    # Matches an is block: {{#is condition}}content{{/is}}
    # Content may include {{else is condition}} and {{else}} clauses which are parsed iteratively
    # Capture groups: [0] full match, [1] tag, [2] operator, [3] expression, [4] full inner content
    IsBlockRegEx = %r{({{#is +#{IsConditions}}}(.+?){{/is}})}m

    # Boundary regex for splitting {{else is condition}} clauses within an is block
    ElseIsBoundaryRegEx = /{{else is +#{IsConditions}}}/
    OverrideTags = /^(embedded_report_|add_item_button_|glyphicon_|template_block_)/

    FunctionalDirectives = %w[shortlink].freeze
    FunctionalDirectiveRegEx = /\[\[[^\]]+\]\]/
    ClientCommonConstantTags = %i[base_url environment_name admin_email default_logo user_session_timeout
                                  allow_users_to_register].freeze

    # Set the methods from certain resources that should be accessible for substitution
    # as if they were real attributes
    ValidMethodsAsAttributes = { player_infos: %i[subject_age rank_name] }.freeze

    NoAutoTitleizeTags = %w[resource_name item_type_name default_embed_resource_name
                            definition_resource_name definition_item_type_name table_name schema_name
                            default_schema_name redcap_event_name role_name].freeze
    #
    # Perform substitutions on the text, using either a Hash of data or an object item.
    # Provide a tag substitution to be used to enclose the substituted items
    #
    # Substitution text examples:
    # {{select_who}} {{player_info.first_name}} {{user.email}}
    #
    # Formatting directives are also available, following ::
    # {{select_who::uppercase}}
    #
    # Functional directives may also be processed as square brackets
    # Example text:
    # [[shortlink https://some-thing.web/join-us/?test_id={{ids.msid}}]]
    #
    # @param all_content [String] the text containing possible {{something.else}} to be substituted
    # @param in_data [Hash | UserBase] represent the substitution data with a Hash or a an object instance
    # @param tag_subs [String] for example 'span class="someclass"'
    # @param ignore_missing [true|false|nil|Symbol] - one of:
    #    :show_tag - show the tag if missing
    #    true - quietly ignore the missing tag
    #    false, nil - raise exception if tag is missing
    # @return [String] resulting text after substitution
    def self.substitute(all_content, data: {}, tag_subs: nil, ignore_missing: false, html_escape_values: false)
      return unless all_content

      all_content = all_content.dup

      # Do an initial check for functional directives, just to see if they exist
      # This is to avoid the situation where a tag results in text like [[some value]]
      # which would then be treated as a functional directive.
      has_functional_directives = all_content.scan(FunctionalDirectiveRegEx).present?

      # Only setup data if there are double curly brackets
      sub_data = setup_data(data) if all_content.index('{{')

      # Replace each if block {{#if ...}}...(optional {{else if ...}}...)...(optional {{else}}...){{/if}}
      if_blocks = all_content.scan(IfBlockRegEx)
      if_blocks.each do |if_block|
        block_container = if_block[0]
        initial_tag = if_block[1]
        inner_content = if_block[2]

        clauses, else_content = parse_if_clauses(initial_tag, inner_content)

        sub_text = nil
        clauses.each do |tag, clause_content|
          tag_value = value_for_tag(tag, sub_data, tag_subs: nil, ignore_missing: true)
          if tag_value.present?
            sub_text = clause_content || ''
            break
          end
        end

        sub_text ||= else_content || ''
        all_content.sub!(block_container, sub_text)
      end

      # Replace each is block {{#is ...}}...(optional {{else is ...}}...)...(optional {{else}}...){{/is}}
      is_blocks = all_content.scan(IsBlockRegEx)
      is_blocks.each do |is_block|
        block_container = is_block[0]
        inner_content = is_block[4]

        clauses, else_content = parse_is_clauses(is_block[1], is_block[2], is_block[3], inner_content)

        sub_text = nil
        clauses.each do |tag, op, exp, clause_content|
          tag_value = value_for_tag(tag, sub_data, tag_subs: nil, ignore_missing: true, original_type: true)
          comp = eval_is_comp(op, tag_value, exp, sub_data, is_block: [block_container])
          if comp
            sub_text = clause_content || ''
            break
          end
        end

        sub_text ||= else_content || ''
        all_content.sub!(block_container, sub_text)
      end

      # Replace each tag {{tag}}
      tags = all_content.scan(/{{#{TagnameRegExString}}}/).uniq
      tags.each do |tag_container|
        tag = tag_container[2..-3]
        begin
          tag_value = value_for_tag(tag, sub_data, tag_subs:, ignore_missing:)
        rescue FphsException => e
          all_content.gsub!(tag_container, "{{FAILED: #{tag}}}")
          Rails.logger.warn "Failed to get tag for simple substitution: #{tag}\n#{all_content}\n#{e}"
          raise
        end

        # Finally, substitute the results into the original text
        tag_value = ERB::Util.html_escape(tag_value) if html_escape_values
        all_content.gsub!(tag_container, tag_value)
      end

      # Unless we have requested to show missing tags, check for {{tag}} left in the text,
      # indicating something was not replaced
      if ignore_missing != :show_tag && ignore_missing != true && all_content.scan(/{{.*}}/).present?
        Rails.logger.warn 'Not all the tags were replaced. This suggests there was an error in the markup. ' \
                          "#{all_content.scan(/{{.*}}/)}"
        raise FphsException, 'Not all the tags were replaced. This suggests there was an error in the markup.'
      end

      if has_functional_directives
        tags = all_content.scan(FunctionalDirectiveRegEx).uniq

        # Setup the data if it wasn't previously setup and there are tags to replace
        sub_data ||= setup_data(data) unless tags.empty?

        # Replace each tag [[tag]], representing functional directives, such as shortlink production
        tags.each do |tag_container|
          tag = tag_container[2..-3]
          tag_value = functional_directive(tag, sub_data, ignore_missing:)

          # Make the replacement
          all_content.gsub!(tag_container, tag_value) if tag_value
        end
      end

      all_content&.gsub!('\{\{', '{{')&.gsub!('\}\}', '}}')

      # Return the resulting text
      all_content
    end

    #
    # Perform a plain substitution of a triple-curly tag, returning the original type,
    # without casting to a string. This allows object / hash data to be retrieved
    # For example: specifying content as '{{{db_object.inner_structure}}}'
    # for data {a:1, inner_structure: {b:2, c:3}, d: 'nothing'}
    # would return the Hash {b:2, c:3}
    # @param [String] content
    # @param [Hash] data
    # @return [Object|nil]
    def self.substitute_plain(content, data: {})
      tagnames = content.match(/{{{(.+)}}}/)
      return content unless tagnames

      tagname = tagnames[1]
      return unless tagname

      sub_data = Formatter::Substitution.setup_data(data)
      Formatter::Substitution.value_for_tag(tagname, sub_data, ignore_missing: true, original_type: true)
    end

    #
    # Handle substitution of data into a template hash, array or string
    def self.substitute_into_template(template, data)
      if template.is_a? Hash
        template.transform_values { |v| substitute_into_template(v, data) }
      elsif template.is_a? Array
        template.map { |r| substitute_into_template(r, data) }
      elsif template.nil?
        nil
      elsif template.include? '{{{'
        substitute_plain(template, data:)
      elsif template.include? '{{'
        substitute(template, data:)
      else
        template
      end
    end

    #
    # Resolve a single substitution tag to its value from the provided data
    # @param tag [String] the tag name, potentially dot-separated (e.g. 'master.first_name')
    # @param sub_data [Hash] substitution data built by {setup_data}
    # @param tag_subs [String, nil] HTML tag to wrap the result in (e.g. 'strong')
    # @param ignore_missing [Symbol, nil] how to handle missing tags:
    #   nil raises an error, :show_tag returns the raw tag, truthy returns ''
    # @param original_type [Boolean, nil] when true (triple-brace), return the raw Ruby object
    #   without converting to String — used by {substitute_plain} for object passthrough
    # @return [Object] the resolved tag value (String unless original_type is set)
    def self.value_for_tag(tag, sub_data, tag_subs: nil, ignore_missing: nil, original_type: nil)
      missing = false

      tagpair = tag.split('.')

      if tagpair.length >= 2
        # For {{tag.attr}} or {{tag.sub.attr}} items, get the association (if needed), then
        # get the actual attribute value

        ref_parts = tagpair[0..-2]
        # Make the current tag just the attribute name, since it may include {{attr::formatting}} to be processed
        tag = tagpair.last
        d = get_assoc(sub_data[:master], ref_parts, sub_data)
      else
        d = sub_data
      end

      d = d.first if d.respond_to? :where
      orig_item = d
      d = record_attributes(d) if d.respond_to? :attributes
      d[:original_item] ||= orig_item if d.is_a?(Hash)

      # Handle formatting directives, following the ::
      tag_split = tag.split('::')
      tag_name = tag_split.first
      first_format_directive = tag_split[1]
      this_ignore_missing = :show_blank if first_format_directive == 'ignore_missing'
      setup_methods_as_attributes(d)

      unless (
               d.is_a?(Hash) &&
               (d&.key?(tag_name.to_s) || d&.key?(tag_name.to_sym))
             ) ||
             tag.index(OverrideTags) ||
             (
               d.is_a?(Enumerable) &&
               (tag_name.to_s == tag_name.to_s.to_i.to_s || tag_name.in?(['first', 'last']))
             )
        unless ignore_missing || this_ignore_missing
          raise FphsException,
                "Data (#{d.class.name}) does not contain the tag '#{tag_name}' " \
                "or :#{tag_name} for #{tagpair}"
        end

        d = {}
        missing = true
      end

      tag_value = if missing
                    if ignore_missing == :show_tag
                      "{{#{tag}}}"
                    elsif original_type && sub_data.is_a?(Hash) && sub_data[:master]
                      # Tag not found in attributes hash, but original_type (triple-brace) requested.
                      # Try resolving as a master association (e.g. {{{player_contacts}}})
                      # so the raw collection is returned for iteration.
                      associated_master_and_configs(sub_data[:master], tag_name)
                    else
                      ''
                    end
                  else
                    get_tag_value d, tag, original_type:
                  end

      # Handle the formatting of html tags for tag substitutions, if they have been specified
      if tag_subs
        tag_subs_type = tag_subs.split(' ').first
        tag_value = "<#{tag_subs}>#{tag_value}</#{tag_subs_type}>"
      elsif original_type
        # tag_value should be returned without casting
      else
        tag_value = tag_value.to_s
      end

      tag_value
    end

    def self.functional_directive(tag, sub_data, ignore_missing: nil)
      tag_parts = tag.split(' ', 2)
      tag_action = tag_parts.first

      unless ignore_missing || tag_action.in?(FunctionalDirectives)
        raise FphsException,
              "Bad message template tag action [[#{tag_action}]] specified"
      end

      handle_shortlink sub_data, tag_parts[1]
    end

    # If the text does not contain any HTML tags, assume it is markdown and format it as HTML
    def self.text_to_html(text)
      return text unless text.is_a? String

      has_html = !text.scan(HtmlRegEx).empty?
      text = Kramdown::Document.new(text, input: 'GFM', hard_wrap: false).to_html.strip.html_safe unless has_html

      text
    end

    #
    # Setup data for substitutions, working with either a provided Hash
    # or building out more detail with an instance
    #
    # @param [Hash | UserBase] item the baseline data to work with
    # @param [Hash] alt_item an additional Hash item to include
    # @return [Hash] the return data structure
    #
    def self.setup_data(item, alt_item = nil)
      if item.is_a?(Hash)
        data = item.dup.symbolize_keys
        # A plain Hash may have a 'master' key that is just data (e.g. a remote API response), so only accept a Master
        master = item[:master]
        master = nil unless master.is_a?(Master)
        master = Master.find(item[:master_id]) if item[:master_id] && !master
      elsif item.is_a?(Array)
        data = item.dup
      elsif item
        item = item.first if item.respond_to? :where
        data = record_attributes(item) if item.respond_to?(:attributes)
        data ||= {}
        data[:original_item] = item
        data[:alt_item] = alt_item
        data['data'] ||= item.data if item.respond_to? :data
        data['save_trigger_results'] = item.save_trigger_results if item.respond_to? :save_trigger_results
        data['background_context'] = item.background_context if item.respond_to? :background_context

        if item.respond_to?(:master)
          master = item.master
        elsif item.is_a? Master
          master = item
        end
        data[:class_name] = item.class.name
      else
        data = {}
      end

      setup_resource_info(data)
      setup_common_constants_tags(data)
      setup_data_for_referenced_item(data, item)
      setup_data_created_by(data, item)
      setup_data_for_master(data, master)
      setup_data_for_item_user(data, item)
      setup_data_for_current_user(data, master, item)
      setup_methods_as_attributes(data)
      setup_set_variables(data, item)
      data
    end

    ##### The following methods are not intended for use outside this class ######

    # Parse the inner content of an if block into an array of [tag, content] clauses
    # and an optional else content string.
    # @param initial_tag [String] the tag from the {{#if tag}} opener
    # @param inner_content [String] everything between {{#if tag}} and {{/if}}
    # @return [Array<Array(String, String)>, String|nil] clauses and else_content
    def self.parse_if_clauses(initial_tag, inner_content)
      clauses = []
      else_content = nil
      remaining = inner_content
      current_tag = initial_tag

      while remaining
        # Look for the next {{else if tag}} or {{else}} boundary
        else_if_match = remaining.match(ElseIfBoundaryRegEx)
        else_match = remaining.match(/{{else}}/)

        # Determine which boundary comes first
        next_boundary = nil
        if else_if_match && else_match
          next_boundary = else_if_match.begin(0) < else_match.begin(0) ? :else_if : :else
        elsif else_if_match
          next_boundary = :else_if
        elsif else_match
          next_boundary = :else
        end

        case next_boundary
        when :else_if
          clauses << [current_tag, remaining[0...else_if_match.begin(0)]]
          current_tag = else_if_match[1]
          remaining = remaining[else_if_match.end(0)..]
        when :else
          clauses << [current_tag, remaining[0...else_match.begin(0)]]
          else_content = remaining[else_match.end(0)..]
          break
        else
          clauses << [current_tag, remaining]
          break
        end
      end

      [clauses, else_content]
    end

    # Parse the inner content of an is block into an array of [tag, op, exp, content] clauses
    # and an optional else content string.
    # @param initial_tag [String] the tag from the {{#is}} opener
    # @param initial_op [String] the operator from the {{#is}} opener
    # @param initial_exp [String] the expression from the {{#is}} opener
    # @param inner_content [String] everything between {{#is ...}} and {{/is}}
    # @return [Array<Array(String, String, String, String)>, String|nil] clauses and else_content
    def self.parse_is_clauses(initial_tag, initial_op, initial_exp, inner_content)
      clauses = []
      else_content = nil
      remaining = inner_content
      current_tag = initial_tag
      current_op = initial_op
      current_exp = initial_exp

      while remaining
        else_is_match = remaining.match(ElseIsBoundaryRegEx)
        else_match = remaining.match(/{{else}}/)

        next_boundary = nil
        if else_is_match && else_match
          next_boundary = else_is_match.begin(0) < else_match.begin(0) ? :else_is : :else
        elsif else_is_match
          next_boundary = :else_is
        elsif else_match
          next_boundary = :else
        end

        case next_boundary
        when :else_is
          clauses << [current_tag, current_op, current_exp, remaining[0...else_is_match.begin(0)]]
          current_tag = else_is_match[1]
          current_op = else_is_match[2]
          current_exp = else_is_match[3]
          remaining = remaining[else_is_match.end(0)..]
        when :else
          clauses << [current_tag, current_op, current_exp, remaining[0...else_match.begin(0)]]
          else_content = remaining[else_match.end(0)..]
          break
        else
          clauses << [current_tag, current_op, current_exp, remaining]
          break
        end
      end

      [clauses, else_content]
    end

    # if the item has its own referenced item (much like an activity log might), then get it
    def self.setup_data_for_referenced_item(data, item)
      data[:item] = record_attributes(item.item) if item.respond_to?(:item) && item.item.respond_to?(:attributes)
    end

    # setup data from created_by_user on item
    def self.setup_data_created_by(data, item)
      data[:created_by_user] = nil
      data[:created_by_user_email] = nil

      return unless item.respond_to?(:created_by_user)

      data[:created_by_user] = item.created_by_user
      data[:created_by_user_email] = item.created_by_user_email
    end

    # setup data for master
    def self.setup_data_for_master(data, master)
      return unless master

      data[:master] = master
      data[:master_id] ||= master.id

      # Check if the master responds to the underlying attribute, since there are times when a query
      # on the masters table returns a very limited set of fields
      return unless master.respond_to? :created_by_user_id

      data[:master_created_by_user] = master.master_created_by_user
      data[:master_created_by_user_email] = master.master_created_by_user&.email

      # Alternative ids are evaluated as needed
      # Associations are evaluated as needed in the data substitution, to avoid slowing everything down
    end

    # Attributes for substitution. User and Admin records never expose their OTP secret
    # or password hash to templates.
    def self.record_attributes(record)
      attrs = record.attributes
      return attrs unless record.is_a?(User) || record.is_a?(Admin)

      attrs.except('otp_secret', 'encrypted_password')
    end

    # setup data for item user_id
    def self.setup_data_for_item_user(data, item)
      iu = item.user if item.respond_to?(:user) && item.respond_to?(:user_id)
      return unless iu.is_a? User

      # Excludes secrets so otp_secret and the password hash never reach template data
      data[:item_user] = record_attributes(iu)
      data[:user_email] = iu.email
      data[:user_preference] = iu.user_preference&.attributes&.dup
      data[:user_contact_info] = iu.contact_info&.attributes&.dup || Users::ContactInfo.new.attributes
    end

    #
    # Resolve the effective current User from substitution data, master, or item.
    # Precedence checks explicit User instances on data first, then `current_user_id`
    # (so plain/YAML hashes can specify a user ID without serializing a User record),
    # and finally falls back to the item, its master, or a User item itself.
    #
    # @param [Hash] data the substitution data hash
    # @param [Master, nil] master associated master record, if any
    # @param [Object] item original source object or hash
    # @return [User, nil] resolved user instance, or nil if none found
    def self.current_user_for_data(data, master, item)
      # Only accept actual User instances; data[:current_user] may be an attributes Hash
      current_user_instance = data[:current_user_instance]
      return current_user_instance if current_user_instance.is_a?(User)

      current_user = data[:current_user]
      return current_user if current_user.is_a?(User)

      # Support plain/persisted hashes that identify the rendering user by ID
      current_user = User.find_by(id: data[:current_user_id]) if data[:current_user_id].present?
      return current_user if current_user.is_a?(User)

      current_user = item.current_user if item.respond_to?(:current_user)
      return current_user if current_user.is_a?(User)

      current_user = master.current_user if master.respond_to?(:current_user)
      return current_user if current_user.is_a?(User)

      item if item.is_a?(User)
    end

    #
    # Populate current_user substitution fields on `data` when a User is resolved.
    #
    # @param [Hash] data the substitution data hash to enrich
    # @param [Master, nil] master associated master record, if any
    # @param [Object] item original source object or hash
    # @return [void]
    def self.setup_data_for_current_user(data, master, item)
      cu = current_user_for_data(data, master, item)
      return unless cu

      # Preserve an existing User instance, and avoid overwriting an explicit User or hash in :current_user
      data[:current_user_instance] = cu unless data[:current_user_instance].is_a?(User)
      # Excludes secrets so otp_secret and the password hash never reach template data
      data[:current_user] ||= record_attributes(cu)
      data[:current_user_email] ||= cu.email
      data[:user_email] ||= cu.email
      data[:current_user_preference] ||= cu.user_preference&.attributes&.dup
      data[:current_user_contact_info] = cu.contact_info&.attributes&.dup || Users::ContactInfo.new.attributes
      data[:current_user_app_type_id] = cu.app_type_id
      data[:current_user_app_type_name] = cu.app_type&.name
      data[:current_user_app_type_label] = cu.app_type&.label
      data[:current_user_password_expires_in] = cu.expires_in

      cur = data[:current_user_roles] = {}
      cu.role_names.each do |rn|
        sym = rn.id_underscore.to_sym
        cur[sym] = rn
      end

      # Make the user's first role available as {{role_name}} for {{#is role_name '===' 'xxx'}} patterns.
      # Uses ||= to avoid overwriting an existing role_name attribute on the primary data object
      # (e.g. when processing Admin::UserRole records that have their own role_name column).
      data[:role_name] ||= cu.role_names.first&.to_s || ''
    end

    #
    # Certain methods in resources should be accessible as attributes for substitution
    # Set these up
    def self.setup_methods_as_attributes(data)
      return unless data.is_a?(Hash)

      orig_obj = data[:original_item]
      rn = data[:resource_name]
      rn ||= orig_obj.resource_name if orig_obj.respond_to?(:resource_name)
      rn = rn&.to_sym
      return unless rn && ValidMethodsAsAttributes[rn]

      ValidMethodsAsAttributes[rn].each do |tag_name|
        data[tag_name] = orig_obj.send(tag_name) if orig_obj.respond_to?(tag_name)
      end
    end

    #
    # Evaluate set_variables from the item's option_type_config and add them to data[:variables].
    # Also merges in any trigger_variables set by the set_variables save trigger.
    # Variables are processed in array order. Each entry has :name, :value, and optional :if condition.
    # Later entries with the same name override earlier ones.
    # Values may contain {{substitution}} tags resolved against the current data.
    # Hash values with :object key are used directly as hash values.
    # @param [Hash] data - the substitution data hash
    # @param [Object] item - the original item instance
    def self.setup_set_variables(data, item)
      return unless data.is_a?(Hash)

      variables = {}

      # Include trigger_variables set by the set_variables save trigger (issue #964)
      if item.respond_to?(:trigger_variables) && item.trigger_variables.present?
        variables.merge!(item.trigger_variables)
      end

      # Include config-level set_variables from option_type_config
      if item.respond_to?(:option_type_config)
        config = item.option_type_config
        if config&.respond_to?(:set_variables) && config.set_variables.present?
          config.set_variables.each do |entry|
            # Evaluate the if condition when present
            if entry[:if].present?
              ca = ConditionalActions.new(entry[:if], item)
              next unless ca.calc_action_if
            end

            value = entry[:value]

            # Handle hash values with :object key
            if value.is_a?(Hash) && value.key?(:object)
              value = value[:object]
              value = value.deep_symbolize_keys if value.respond_to?(:deep_symbolize_keys)
            elsif value.is_a?(String) && value.include?('{{')
              # Substitute tags in the value string
              value = substitute(value, data:, ignore_missing: true)
            end

            variables[entry[:name].to_sym] = value
          end
        end
      end

      data[:variables] = variables if variables.present?
    end

    #
    # Get the current tag value from the data, and format it
    # Any number of :: separated formatting operators will be applied in the order the appear
    #
    # @param [Hash] data from {substitute}
    # @param [String] tag_and_operator tag name and optionally formatting operators after ::
    # @param [Boolean] original_type - if true, return the original type of the tag value, without formatting based on the class
    # @return [String] result
    #
    def self.get_tag_value(data, tag_and_operator, original_type: nil)
      tagp = tag_and_operator.split('::')
      tag = tagp.first

      if data.is_a?(Enumerable) && (tag.to_i.to_s == tag || tag.in?(['first', 'last']))
        tag = case tag
              when 'first' then '0'
              when 'last' then '-1'
              else tag
              end
        orig_val = data[tag.to_i]
      else
        # Guard against plain-Hash :current_user values (e.g. from reloaded YAML) crashing formatters
        current_user = data[:current_user_instance] if data[:current_user_instance].is_a?(User)
        current_user ||= data[:current_user] if data[:current_user].is_a?(User)

        return template_block tag, data if tag.start_with? 'template_block_'
        return glyphicon tag, data if tag.start_with? 'glyphicon_'
        return run_embedded_report tag, data if tag.start_with? 'embedded_report_'
        return add_item_button tag, data if tag.start_with? 'add_item_button_'

        orig_val = data[tag] || data[tag.to_sym]
      end

      res = orig_val || ''

      res = Formatter::Formatters.formatter_do(res.class, res, current_user:) unless original_type

      return if res.nil? && tagp[1] != 'ignore_missing'

      # Automatically titleize names (only if the returned value is a string)
      if res.is_a?(String) &&
         tagp.length == 1 &&
         (tag == 'name' || tag.end_with?('_name')) &&
         !tag.in?(NoAutoTitleizeTags)
        tagp << 'titleize'
      end
      tagp[1..].each do |op|
        res = TagFormatter.format_with(op, res, orig_val, current_user, tag, data)
      end

      res
    end

    #
    # Find the source item to call an embedded report or add an item with
    def self.source_for(data)
      if data[:original_item].respond_to?(:referring_record) && data[:original_item].referring_record
        list_item = data[:original_item].referring_record
        list_id = list_item.id
        list_master_id = list_item.master_id if list_item.respond_to?(:master_id)
      else
        list_item = data[:original_item]
        list_id = list_item[:id]
        list_master_id = list_item[:master_id]
      end
      [list_item, list_id, list_master_id]
    end

    def self.template_block(tag, data)
      block_name = tag.sub('template_block_', '').gsub('_', ' ')
      ApplicationController.helpers.template_block(block_name, data:)
    end

    def self.glyphicon(tag, _data)
      icon = tag.sub('glyphicon_', '').gsub('_', '-')

      "<span class=\"glyphicon glyphicon-#{icon}\"></span>".html_safe
    end

    def self.run_embedded_report(tag, data)
      report_name = tag.sub('embedded_report_', '')
      list_item, list_id, list_master_id = source_for(data)
      list_type = list_item.class.name

      Reports::Template.embedded_report report_name, list_id, list_type, list_master_id
    end

    def self.add_item_button(tag, data)
      model_name = tag.sub('add_item_button_', '')

      if model_name.start_with? 'to_master_'
        _, _, add_to_master = source_for(data)
        model_name = model_name.sub('to_master_', '')
      elsif model_name.start_with? 'to_temporary_master_'
        add_to_master = -1
        model_name = model_name.sub('to_temporary_master_', '')
      end

      Formatter::AddItemButton.markup model_name, add_to_master
    end

    # Associations that are allowable when getting model associations to resolve tags
    def self.allowable_master_associations
      (Master.get_all_associations +
        Master.get_all_associations(:has_one) -
        %w[not_trackers not_tracker_histories trackers_item_flags]).uniq
    end

    # Associations that are allowable when getting model associations to resolve tags
    def self.allowable_associations(from_item)
      return [] unless from_item.respond_to? :reflect_on_all_associations

      (from_item.reflect_on_all_associations.map { |a| a.name.to_s } -
        %w[not_trackers not_tracker_histories trackers_item_flags]).uniq
    end

    #
    # Get requested master association into its own data item
    # such as data[:ipa_appointments]. The attributes of the first record from the
    # association are added to this entry, and returned.
    #
    # Allow data item to retrieve data from based on a chain of one or more associations / references
    # Associations / references are chained with dots. Only the final item's attributes are returned
    #
    #
    # @param [Master] master the current master instance
    # @param [String|Symbol] ref_parts - array of parts specifying the association to get
    # @param [Hash] data passed from {substitute}, which will gain an entry [:<name>]
    # @return [Hash] just this particular association result (the first records attributes)
    def self.get_assoc(master, ref_parts, data)
      begin
        res_data = data
        item_reference = false
        current_user_instance = data[:current_user_instance] if data.is_a?(Hash)
        ref_parts.each do |name|
          # Get the associated item, based on the current part of the substitution name
          res_data = get_associated_item(master, name, res_data, item_reference:, current_user_instance:)
          if res_data.is_a?(Hash)
            if res_data[:current_user_instance].is_a?(User)
              # Propagate resolved user context down to deeper nested plain hashes
              current_user_instance = res_data[:current_user_instance]
            elsif res_data.key?(:current_user_instance) || res_data.key?(:current_user_id) ||
                  res_data[:current_user].is_a?(User)
              # If this hash explicitly specified a user key that didn't resolve, don't leak the parent user below it
              current_user_instance = nil
            end
          end

          break unless res_data.present?

          item_reference = true
        end

        # Skip setup_data for raw Array results (e.g. from json_parse/yaml_parse)
        res_data = setup_data res_data if res_data && !res_data.is_a?(Array)

        return unless res_data
      rescue StandardError => e
        an = ref_parts.join('.').to_sym
        Rails.logger.error "Get associations for #{an} failed: #{e}"
        Rails.logger.error e.short_string_backtrace
      end

      res_data
    end

    #
    # Get requested master association into its own data item
    # such as data[:ipa_appointments].
    #
    # Special names, which are not actual associations but work like them are:
    # - ids: alternative id / value pairs
    # - parent_item:
    # - referring_record: the record referring to this item (such as an activity log referring to a dynamic model)
    # - latest_reference: the most recent reference from the record
    # - embedded_item: the direct embedded item
    #
    # @param [Master] master the current master instance
    # @param [String|Symbol] name the association to get
    # @param [Hash | ActiveRecord::Model] data: object or data passed
    #    from {substitute}, from which the association or reference should be found
    # @param [Boolean] item_reference True if getting association / reference from an item rather than the master
    # @param [User, nil] current_user_instance parent user context to inherit into plain hashes
    # @return [ActiveRecord::Model, Hash, Array, nil] resolved association, plain hash, or collection
    #
    def self.get_associated_item(master, name, data, item_reference: false, current_user_instance: nil)
      data, is_index = init_associated_data(name, data)
      # Inherit parent user into plain hashes before setup_data so nested hashes without a user still format properly
      data = inherit_current_user(data, current_user_instance) if data.is_a?(Hash)
      # Skip setup_data for raw Array results (e.g. from json_parse/yaml_parse) —
      # setup_data is designed for Hash/object data and will corrupt a plain Array.
      data = setup_data data if data && !data.is_a?(Array)
      return unless data

      # Preserve incoming user context through Array steps (whose elements aren't run through setup_data yet)
      context_user = data[:current_user_instance] if data.is_a?(Hash)
      context_user ||= current_user_instance if data.is_a?(Array)
      item = data[:original_item] if data.is_a? Hash
      item ||= data
      return inherit_current_user(item, context_user) if is_index

      res = associated_reference(name, data, item, item_reference)
      # If we found a value already, return it (carrying user context if it is a plain Hash)
      return inherit_current_user(res, context_user) unless res == :no_value

      res = associated_master_and_configs(master, name)
      inherit_current_user(res, context_user)
    end

    #
    # Carry `current_user_instance` onto a plain Hash unless that Hash already defines
    # its own user (`current_user_instance`, a `User` in `current_user`, or `current_user_id`).
    # ActiveRecord models and other non-Hash objects are returned untouched.
    #
    # @param [Object] data candidate substitution target
    # @param [User, nil] current_user_instance parent user context to inherit
    # @return [Object] duplicated symbolized Hash with user context, or original object unchanged
    def self.inherit_current_user(data, current_user_instance)
      return data unless data.is_a?(Hash) && current_user_instance.is_a?(User)

      # Dup and symbolize so we never mutate caller hashes (e.g. extra_substitutions)
      data = data.dup.symbolize_keys
      has_own_user = data[:current_user_instance].is_a?(User) ||
                     data[:current_user].is_a?(User) || data[:current_user_id].present?
      data[:current_user_instance] = current_user_instance unless has_own_user
      data
    end

    def self.associated_reference(name, data, item, item_reference)
      symname = name.to_sym
      name = name.to_s

      if data.is_a?(Hash) && data.keys.include?(symname)
        data[symname]
      elsif name == 'parent_item' && item.respond_to?(:container)
        item.container&.parent_item
      elsif name == 'current_user' && item.respond_to?(:current_user)
        item.current_user
      elsif name == 'referring_record' && item.respond_to?(:referring_record)
        item.referring_record
      elsif name == 'top_referring_record' && item.respond_to?(:top_referring_record)
        item.top_referring_record
      elsif name == 'latest_reference' && item.respond_to?(:latest_reference)
        item.latest_reference
      elsif name == 'embedded_item' && item.respond_to?(:embedded_item)
        item.embedded_item
      elsif name == 'constants'
        # Options constants — convert to plain Hash for tag substitution compatibility
        item.versioned_definition.options_constants&.to_h if item.respond_to?(:versioned_definition)
      elsif name == 'variables'
        # Set variables from option type config
        data[:variables] if data.is_a?(Hash)
      elsif name.in?(allowable_associations(item.class))
        item.send(name)
      elsif item_reference
        # Match model reference by underscored to record type, or if not matched by the resource name
        # The latter allows activity logs to be matched on their extra log type too.
        # Note - beware to ensure the activity log type is singular before the extra log type
        #   activity_log__player_contact__step_1 NOT activity_log__player_contact**s**__step_1
        imr = item.model_references
        imr.select { |mr| mr.to_record_type_us == name.singularize }
           .first&.to_record ||
          imr.select { |mr| mr.to_record.resource_name.to_s == name }
             .first&.to_record
      else
        :no_value
      end
    end

    def self.init_associated_data(name, data)
      name = name.to_s
      anumber = name.to_i
      is_index = false
      data = if name == 'first' && data.respond_to?(:first)
               is_index = true
               data.first
             elsif name == 'last' && data.respond_to?(:last)
               is_index = true
               data.last
             elsif name == 'json_parse' && data.is_a?(String)
               is_index = true
               JSON.parse(data) if data.present?
             elsif name == 'yaml_parse' && data.is_a?(String)
               is_index = true
               YAML.safe_load(data) if data.present?
             elsif anumber.to_s == name && data.is_a?(Enumerable)
               is_index = true
               data[anumber]
             elsif data.respond_to? :where
               data.first
             else
               data
             end

      [data, is_index]
    end

    # These tests rely on this item having a master set.
    # If it isn't set, just return nil. If it is set, continue through the master related tests.
    def self.associated_master_and_configs(master, name)
      name = name.to_s
      if !master
        nil
      elsif name == 'ids'
        master.alternative_ids
      elsif name == 'app_protocols' && master.current_user
        Classification::Protocol
          .enabled
          .where(
            app_type_id: [master.current_user.app_type_id, nil]
          )
          .order(position: :asc)
          .first
      elsif name == 'app_configurations' && master.current_user
        Admin::AppConfiguration.all_for(master.current_user)
      elsif name.in? allowable_master_associations
        master.send(name)
      end
    end

    #
    # Handle the substitution result for [[shortlink url]] functional directive
    #
    # @param [Hash] sub_data generated in {substitute}
    # @param [String] tag_args the url to process
    # @return [String] resulting text for substitution
    #
    def self.handle_shortlink(sub_data, tag_args)
      sl = DynamicModel::ZeusShortLink.new

      raise FphsException, "No master set for create_link: #{sub_data}" unless sub_data[:master]

      res = sl.create_link(tag_args,
                           master: sub_data[:master],
                           batch_user: true,
                           for_item: sub_data[:alt_item] || sub_data[:original_item])

      res[:short_link_instance]&.short_url
    end

    #
    # Common constants tags
    # @param [Hash] data - hash to set up with common constants
    def self.setup_common_constants_tags(data)
      data.merge!(common_constants_tags)
    end

    # Return the common constants explicitly approved for client-side use.
    # @return [Hash] browser-safe common substitution constants
    def self.client_common_constants
      common_constants_tags.slice(*ClientCommonConstantTags)
    end

    # Build common substitution constants once so the client allowlist and backend
    # substitutions always use the same source values.
    # @return [Hash] all server-side common substitution constants
    def self.common_constants_tags
      {
        now: ::Time.current,
        base_url: Settings::BaseUrl,
        admin_email: Settings::AdminEmail,
        environment_name: Settings::EnvironmentName,
        password_age_limit: Settings::PasswordAgeLimit,
        password_reminder_days: Settings::PasswordReminderDays,
        password_max_attempts: Settings::PasswordMaxAttempts,
        password_min_entropy: Settings::PasswordConfig[:min_entropy],
        password_min_length: Settings::PasswordConfig[:min_length],
        password_regex_requirements: Settings::PasswordConfig[:regex_requirements],
        password_unlock_time_mins: Settings::PasswordUnlockTimeMins,
        user_session_timeout: (Settings::UserTimeout.to_i / 60),
        mfa_disabled: User.two_factor_auth_disabled,
        login_issues_url: Settings::LoginIssuesUrl,
        allow_users_to_register: Settings::AllowUsersToRegister ? true : nil,
        did_not_receive_confirmation_instructions_url: Settings::DidntReceiveConfirmationInstructionsUrl,
        notifications_from_email: Settings::NotificationsFromEmail,
        two_factor_auth_issuer: Settings::TwoFactorAuthIssuer,
        allow_admins_to_manage_admins: Settings::AllowAdminsToManageAdmins,
        invitation_code: Settings::InvitationCode,
        default_logo: Settings::DefaultLogo
      }
    end

    def self.setup_resource_info(data)
      item = data[:original_item]
      data[:resource_name] = item.resource_name if item.respond_to?(:resource_name)
      data[:table_name] = item.class.table_name if item.class.respond_to?(:table_name)
      data[:item_type_name] = item.full_item_type_name if item.respond_to?(:full_item_type_name)

      idef = item.class.definition if item.class.respond_to? :definition
      return unless idef.is_a?(ActivityLog)

      data[:definition_resource_name] = idef.resource_name
      data[:definition_item_type_name] = idef.item_type_name

      if idef.respond_to?(:default_embed_resource_name)
        data[:default_embed_resource_name] = idef.default_embed_resource_name(item.extra_log_type)
      end

      nil
    end

    def self.eval_is_comp(operator, tag_value, exp, sub_data, is_block: nil)
      if exp
        exp = if exp.length > 1 && exp.first.match(/#{StartQuote}/) && exp.last.match(/#{EndQuote}/)
                exp[1..-2]
              elsif exp.to_i.to_s == exp
                exp.to_i
              elsif exp.downcase == 'null'
                nil
              elsif exp.blank?
                raise FphsException,
                      "Can't eval expected value when it is blank (with no surrounding quotes): " \
                      "#{is_block && is_block[0]}"
              else
                value_for_tag(exp, sub_data, tag_subs: nil, ignore_missing: true, original_type: true)
              end
      end

      if exp.is_a?(Integer)
        if tag_value.blank?
          tag_value = nil
        elsif tag_value.to_i.to_s == tag_value
          tag_value = tag_value.to_i
        end
      end

      res, no_operator = compare_string_or_list(operator, tag_value, exp)

      return res unless no_operator

      if no_operator && !tag_value.is_a?(Integer)
        raise FphsException,
              "Unknown comparison operator for {{#is}}: #{operator}"
      end

      res, no_operator = compare_number(operator, tag_value, exp)
      raise FphsException, "Unknown comparison operator for integer {{#is}}: #{operator}" if no_operator

      res
    end

    def self.compare_string_or_list(operator, tag_value, exp)
      res = case operator
            when '==='
              (tag_value.blank? && exp.blank?) || tag_value == exp
            when '!=='
              !((tag_value.blank? && exp.blank?) || tag_value == exp)
            when '!='
              !((tag_value.blank? && exp.blank?) || tag_value == exp)
            when '=='
              (tag_value.blank? && exp.blank?) || tag_value == exp
            when 'in'
              tag_value.in?(exp)
            when '!in'
              !tag_value.in?(exp)
            when 'includes'
              if tag_value.is_a?(String)
                tag_value.match(/#{exp}/)
              else
                tag_value.include?(exp)
              end
            when '!includes'
              if tag_value.is_a?(String)
                !tag_value.match(/#{exp}/)
              else
                !tag_value.include?(exp)
              end
            else
              no_operator = true unless tag_value.blank? || exp.nil?
              nil
            end

      [res, no_operator]
    end

    def self.compare_number(operator, tag_value, exp)
      res = case operator
            when '>='
              tag_value >= exp
            when '<='
              tag_value <= exp
            when '>'
              tag_value > exp
            when '<'
              tag_value < exp
            when '&gt;='
              tag_value >= exp
            when '&lt;='
              tag_value <= exp
            when '&gt;'
              tag_value > exp
            when '&lt;'
              tag_value < exp
            else
              no_operator = true
              nil
            end
      [res, no_operator]
    end
  end
end

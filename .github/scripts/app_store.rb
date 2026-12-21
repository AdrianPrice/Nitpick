# frozen_string_literal: true

require 'base64'
require 'json'
require 'net/http'
require 'openssl'

class AppStore
  def initialize
    @key = OpenSSL::PKey.read(ENV.fetch('ASC_PRIVATE_KEY'))
    @key_id = ENV.fetch('ASC_KEY_ID').strip
    @issuer = ENV.fetch('ASC_ISSUER_ID').strip
  end

  def token
    now = Time.now.to_i
    header = { alg: 'ES256', kid: @key_id, typ: 'JWT' }
    payload = { iss: @issuer, iat: now, exp: now + 300, aud: 'appstoreconnect-v1' }
    message = [header, payload].map { |part| encode(part.to_json) }.join('.')
    # OpenSSL returns ASN.1 integers. ES256 JWT signatures use two 32-byte fields.
    signature = @key.sign('SHA256', message)
    raw = OpenSSL::ASN1.decode(signature).value.map { |n| n.value.to_s(2).rjust(32, "\0") }.join
    "#{message}.#{encode(raw)}"
  end

  def get(path, params = {})
    request(Net::HTTP::Get, path, params)
  end

  def create(type, attributes, relationships)
    request(Net::HTTP::Post, type, {}, { type: type, attributes: attributes, relationships: relationships }.compact).fetch('data')
  end

  def update(type, id, attributes)
    request(Net::HTTP::Patch, "#{type}/#{id}", {}, type: type, id: id, attributes: attributes)
  end

  def self.error_messages(errors)
    errors.flat_map do |error|
      # Review validation often returns a generic 409 with the actual causes
      # grouped by resource. Keep resource IDs and submitted values out of CI.
      related = error.dig('meta', 'associatedErrors') || {}
      causes = related.values.flatten.map do |cause|
        [cause['code'], cause.dig('source', 'pointer'), cause['title']].compact.join(' ')
      end
      [error['detail'] || error['title'] || error['code'], *causes]
    end.compact.uniq
  end

  private

  def encode(value)
    Base64.urlsafe_encode64(value, padding: false)
  end

  def request(method, path, params, data = nil)
    uri = URI("https://api.appstoreconnect.apple.com/v1/#{path}")
    uri.query = URI.encode_www_form(params) unless params.empty?
    req = method.new(uri)
    req['Authorization'] = "Bearer #{token}"
    if data
      req.content_type = 'application/json'
      req.body = JSON.generate(data: data)
    end
    response = Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: 15, read_timeout: 60) do |http|
      http.request(req)
    end
    unless response.is_a?(Net::HTTPSuccess)
      errors = self.class.error_messages(JSON.parse(response.body).fetch('errors', []))
      raise "App Store Connect #{response.code} on #{path}: #{errors.join(', ')}"
    end
    JSON.parse(response.body) if response.body
  end
end

class Release
  APP = '6763750494'
  PLATFORM = 'MAC_OS'
  PENDING = %w[WAITING_FOR_REVIEW IN_REVIEW ACCEPTED PENDING_APPLE_RELEASE
               PENDING_DEVELOPER_RELEASE PROCESSING_FOR_DISTRIBUTION WAITING_FOR_EXPORT_COMPLIANCE].freeze
  EDITABLE = %w[PREPARE_FOR_SUBMISSION READY_FOR_REVIEW].freeze

  def initialize(api, number)
    @api = api
    @number = number
  end

  def plan
    versions = @api.get("apps/#{APP}/appStoreVersions", 'filter[platform]' => PLATFORM,
                        'include' => 'build', 'limit' => 200)
    latest = versions.fetch('data').max_by { |v| components(v['attributes']['versionString']) }
    attrs = latest.fetch('attributes')
    version = attrs.fetch('versionString')
    state = attrs.fetch('appVersionState')
    puts "Nitpick macOS #{version} is #{state}."
    id = latest.dig('relationships', 'build', 'data', 'id')
    current = versions.fetch('included', []).find { |b| b['type'] == 'builds' && b['id'] == id }
    build = current&.dig('attributes', 'version')

    if EDITABLE.include?(state)
      raise 'An unrelated App Store draft exists. Resolve it before retrying.' unless build == @number
      return { action: 'resume', version: version }
    end
    raise "Check #{version} in App Store Connect before retrying." unless PENDING.include?(state) || state == 'READY_FOR_DISTRIBUTION'
    return { action: 'done' } if build == @number
    if build && (components(build) <=> components(@number)).positive?
      raise 'Cannot submit an older build over the current version.'
    end
    return { action: 'wait' } if PENDING.include?(state)

    major, minor, patch = components(version)
    next_version = [major, minor || 0, (patch || 0) + 1].join('.')
    { action: find_build(next_version) ? 'resume' : 'upload', version: next_version }
  end

  def submit(version, notes)
    build = wait_for_build(version)
    # Re-read after processing. Never replace an intervening upload or review.
    current = plan
    return if current[:action] == 'done'
    raise 'App Store version changed during processing.' unless current == { action: 'resume', version: version }

    existing = @api.get("apps/#{APP}/appStoreVersions", 'filter[platform]' => PLATFORM,
                        'filter[versionString]' => version, 'include' => 'build').fetch('data').first
    if existing && existing.dig('relationships', 'build', 'data', 'id') != build.fetch('id')
      raise 'The selected build changed. Check the App Store draft before retrying.'
    end
    store_version = existing || @api.create('appStoreVersions',
      { platform: PLATFORM, versionString: version, releaseType: 'AFTER_APPROVAL' },
      { app: link('apps', APP), build: link('builds', build.fetch('id')) })
    id = store_version.fetch('id')
    raise 'Unexpected release setting.' unless store_version.dig('attributes', 'releaseType') == 'AFTER_APPROVAL'

    if store_version.dig('attributes', 'appVersionState') == 'PREPARE_FOR_SUBMISSION'
      update_notes(id, notes)
      drafts = @api.get('reviewSubmissions', 'filter[app]' => APP, 'filter[platform]' => PLATFORM,
                        'filter[state]' => 'READY_FOR_REVIEW', 'include' => 'items')
      empty = drafts.fetch('data').find { |d| d.dig('relationships', 'items', 'data') == [] }
      draft = empty || @api.create('reviewSubmissions', { platform: PLATFORM }, { app: link('apps', APP) })
      @api.create('reviewSubmissionItems', nil, { reviewSubmission: link('reviewSubmissions', draft.fetch('id')),
                                                 appStoreVersion: link('appStoreVersions', id) })
    end
    submit_draft(id, build.fetch('id'))
    puts "Submitted Nitpick #{version} (#{@number}) for review with automatic release after approval."
  end

  private

  def update_notes(id, notes)
    response = @api.get("appStoreVersions/#{id}/appStoreVersionLocalizations", 'limit' => 50)
    raise 'Incomplete list of App Store localizations.' if response.dig('links', 'next')
    locales = response.fetch('data')
    raise 'No App Store localizations found.' if locales.empty?

    # The submit runner can be newer than the queued merge. Match its exact
    # reviewed summary, and validate every translation before the first PATCH.
    catalog = File.join(__dir__, 'release_notes.json')
    translations = File.exist?(catalog) ? JSON.parse(File.read(catalog)).fetch(notes, {}) : {}
    updates = locales.map do |entry|
      locale = entry.fetch('attributes').fetch('locale')
      text = translations.fetch(locale) { notes if locale == 'en' || locale.start_with?('en-') }
      unless text.is_a?(String) && (1..4000).cover?(text.strip.size)
        raise "Missing or invalid What's New for #{locale}. Check release_notes.json before retrying."
      end
      [entry.fetch('id'), text.strip]
    end
    updates.each { |key, text| @api.update('appStoreVersionLocalizations', key, whatsNew: text) }
  end

  def components(version)
    version.split('.').map { |n| Integer(n, 10) }
  end

  def link(type, id)
    { data: { type: type, id: id } }
  end

  def find_build(version)
    @api.get('builds', 'filter[app]' => APP, 'filter[preReleaseVersion.platform]' => PLATFORM,
             'filter[preReleaseVersion.version]' => version, 'filter[version]' => @number).fetch('data').first
  end

  def wait_for_build(version)
    60.times do
      build = find_build(version)
      case build&.dig('attributes', 'processingState')
      when 'VALID' then return build
      when 'INVALID', 'FAILED' then raise 'Apple rejected the uploaded build. Check App Store Connect.'
      end
      sleep 30
    end
    raise 'Build processing timed out. The next run will check the same build.'
  end

  def submit_draft(id, build_id)
    # A submission can contain multiple unrelated products. Only send this one version.
    24.times do
      version = @api.get("appStoreVersions/#{id}", 'include' => 'build').fetch('data')
      unless version.dig('relationships', 'build', 'data', 'id') == build_id &&
             version.dig('attributes', 'releaseType') == 'AFTER_APPROVAL'
        raise 'The release settings or build changed before submission.'
      end
      unless version.dig('attributes', 'appVersionState') == 'READY_FOR_REVIEW'
        sleep 5
        next
      end
      drafts = @api.get('reviewSubmissions', 'filter[app]' => APP, 'filter[platform]' => PLATFORM,
                        'filter[state]' => 'READY_FOR_REVIEW', 'include' => 'appStoreVersionForReview')
      draft = drafts.fetch('data').find { |d| d.dig('relationships', 'appStoreVersionForReview', 'data', 'id') == id }
      if draft
        draft_id = draft.fetch('id')
        items = @api.get("reviewSubmissions/#{draft_id}/items", 'include' => 'appStoreVersion')
        entries = items.fetch('data')
        unless entries.size == 1 && entries.first.dig('relationships', 'appStoreVersion', 'data', 'id') == id
          raise 'Review draft contains unexpected items. Check App Store Connect.'
        end
        return @api.update('reviewSubmissions', draft_id, submitted: true)
      end
      sleep 5
    end
    raise 'Review draft not ready. The next run will check again.'
  end
end

if $PROGRAM_NAME == __FILE__
  %w[ASC_KEY_ID ASC_ISSUER_ID ASC_PRIVATE_KEY].each do |name|
    abort "Missing #{name} in the app-store environment." if ENV[name].to_s.strip.empty?
  end
  release = Release.new(AppStore.new, ENV.fetch('BUILD_NUMBER'))
  case ARGV.fetch(0)
  when 'plan'
    plan = release.plan
    puts "Release plan: #{plan[:action]} #{plan[:version]}"
    File.open(ENV.fetch('GITHUB_OUTPUT'), 'a') { |out| plan.each { |k, v| out.puts "#{k}=#{v}" } }
  when 'submit'
    notes = ENV.fetch('RELEASE_NOTES').strip
    abort 'Release notes must be 1–4000 characters.' unless (1..4000).cover?(notes.size)
    release.submit(ENV.fetch('VERSION'), notes)
  else
    abort 'Expected plan or submit.'
  end
end

# frozen_string_literal: true

require 'minitest/autorun'
require_relative 'app_store'

class ReleaseTest < Minitest::Test
  # This test double never constructs a token or opens a network connection.
  class FakeStore
    attr_reader :responses, :writes, :build_query

    def initialize
      @responses = { 'builds' => [], 'version' => [] }
      @writes = []
    end

    def get(path, params = {})
      @build_query = params if path == 'builds'
      path = 'version' if params['filter[versionString]']
      result = @responses.fetch(path)
      result.is_a?(Array) ? { 'data' => result } : result
    end

    def create(type, attrs, links)
      @writes << [type, attrs, links]
      @responses.fetch("create/#{type}")
    end

    def update(type, id, attrs)
      @writes << [type, id, attrs]
    end
  end

  def setup
    @api = FakeStore.new
    @release = Release.new(@api, '31')
    @data = @api.responses
    current('READY_FOR_DISTRIBUTION', '3')
  end

  def related(key, id)
    { 'relationships' => { key => { 'data' => { 'id' => id } } } }
  end

  def current(state, number, version = '1.0.1')
    attrs = { 'versionString' => version, 'appVersionState' => state, 'releaseType' => 'AFTER_APPROVAL' }
    record = related('build', "b#{number}").merge('id' => "v#{version}", 'attributes' => attrs)
    @data["apps/#{Release::APP}/appStoreVersions"] = {
      'data' => [record],
      'included' => [{ 'type' => 'builds', 'id' => "b#{number}", 'attributes' => { 'version' => number } }]
    }
    record
  end

  def uploaded
    @data['builds'] = [{ 'id' => 'b31', 'attributes' => { 'version' => '31', 'processingState' => 'VALID' } }]
    @data['appStoreVersions/v1.0.2'] = { 'data' => related('build', 'b31').merge('attributes' => {
      'appVersionState' => 'READY_FOR_REVIEW', 'releaseType' => 'AFTER_APPROVAL'
    }) }
    @data['reviewSubmissions'] = [related('appStoreVersionForReview', 'other').merge('id' => 'unrelated'),
                                  related('appStoreVersionForReview', 'v1.0.2').merge('id' => 'ours')]
    @data['reviewSubmissions/ours/items'] = [related('appStoreVersion', 'v1.0.2')]
  end

  def test_next_patch_and_resume_after_upload
    assert_equal({ action: 'upload', version: '1.0.2' }, @release.plan)
    uploaded
    assert_equal({ action: 'resume', version: '1.0.2' }, @release.plan)
    assert_equal({ 'filter[app]' => '6763750494', 'filter[preReleaseVersion.platform]' => 'MAC_OS',
                   'filter[preReleaseVersion.version]' => '1.0.2', 'filter[version]' => '31' }, @api.build_query)
  end

  def test_review_errors_show_the_affected_fields_without_disclosing_values
    cause = { 'code' => 'ENTITY_ERROR.REQUIRED', 'title' => 'A field is required',
              'source' => { 'pointer' => '/data/attributes/contactEmail' }, 'detail' => 'private value' }
    errors = [{ 'detail' => 'Cannot review', 'meta' => {
      'associatedErrors' => { '/v1/appStoreVersions/123' => [cause, cause] }
    } }, { 'detail' => 'Other issue' }]
    assert_equal ['Cannot review', 'ENTITY_ERROR.REQUIRED /data/attributes/contactEmail A field is required',
                  'Other issue'], AppStore.error_messages(errors)
  end

  def test_waits_for_previous_review_and_avoids_duplicate_submissions
    current('READY_FOR_DISTRIBUTION', '32.1')
    assert_raises(RuntimeError) { @release.plan }
    current('IN_REVIEW', '3.0')
    assert_equal({ action: 'wait' }, @release.plan)
    current('IN_REVIEW', '30')
    assert_equal({ action: 'wait' }, @release.plan)
    %w[WAITING_FOR_REVIEW READY_FOR_DISTRIBUTION].each do |state|
      current(state, '31', '1.0.2')
      assert_equal({ action: 'done' }, @release.plan)
    end
    current('PREPARE_FOR_SUBMISSION', '30')
    assert_raises(RuntimeError) { @release.plan }
    assert_empty @api.writes
  end

  def test_stops_if_a_different_build_was_selected_during_processing
    uploaded
    @data['version'] = [related('build', 'other')]
    error = assert_raises(RuntimeError) { @release.submit('1.0.2', 'Notes') }
    assert_includes error.message, 'selected build changed'
    assert_empty @api.writes
  end

  def prepare_localizations(*locales)
    uploaded
    @data['create/appStoreVersions'] = {
      'id' => 'v1.0.2', 'attributes' => { 'appVersionState' => 'PREPARE_FOR_SUBMISSION', 'releaseType' => 'AFTER_APPROVAL' }
    }
    @data['appStoreVersions/v1.0.2/appStoreVersionLocalizations'] = locales.map do |locale|
      { 'id' => "loc-#{locale}", 'attributes' => { 'locale' => locale } }
    end
    @data['create/reviewSubmissions'] = { 'id' => 'ours' }
    @data['create/reviewSubmissionItems'] = {}
  end

  def test_submits_only_the_matching_build_and_draft
    prepare_localizations('en-AU')
    @release.submit('1.0.2', 'Notes')

    version, notes, draft, item, submit = @api.writes
    assert_equal({ platform: 'MAC_OS', versionString: '1.0.2', releaseType: 'AFTER_APPROVAL' }, version[1])
    assert_equal 'b31', version[2].dig(:build, :data, :id)
    assert_equal ['appStoreVersionLocalizations', 'loc-en-AU', { whatsNew: 'Notes' }], notes
    assert_equal 'reviewSubmissions', draft[0]
    assert_equal 'ours', item[2].dig(:reviewSubmission, :data, :id)
    assert_equal 'v1.0.2', item[2].dig(:appStoreVersion, :data, :id)
    assert_equal ['reviewSubmissions', 'ours', { submitted: true }], submit
    assert_equal 5, @api.writes.size
  end

  def test_all_english_regions_can_use_a_new_summary_without_translations
    prepare_localizations('en-AU', 'en-CA', 'en-GB', 'en-US')
    @release.submit('1.0.2', 'Another release')
    assert_equal ['Another release'] * 4, @api.writes[1, 4].map { |entry| entry.last[:whatsNew] }
  end

  def test_review_release_has_customer_copy_for_each_language
    summary = 'Review agent changes across branches, keep feedback between passes and commit selected files safely'
    locales = %w[ar-SA ca cs da de-DE el es-ES es-MX fi fr-CA fr-FR he hi hr hu id it ja ko ms nl-NL no
                 pl pt-BR pt-PT ro ru sk sv th tr uk vi zh-Hans zh-Hant]
    prepare_localizations('en-US', *locales)
    @release.submit('1.0.2', summary)
    notes = @api.writes.select { |entry| entry.first == 'appStoreVersionLocalizations' }
                .to_h { |_, id, attrs| [id, attrs[:whatsNew]] }
    assert_equal summary, notes.fetch('loc-en-US')
    locales.each { |locale| refute_equal summary, notes.fetch("loc-#{locale}") }
    assert_includes notes['loc-fr-FR'], 'branches'
    assert_includes notes['loc-ja'], 'ブランチ'
    assert_includes notes['loc-pt-PT'], 'ficheiros'
  end

  def test_unknown_summary_never_reuses_an_old_translation_or_writes_partial_notes
    prepare_localizations('en-AU', 'fr-FR')
    @data['version'] = [current('PREPARE_FOR_SUBMISSION', '31', '1.0.2')]
    error = assert_raises(RuntimeError) { @release.submit('1.0.2', 'A different release') }
    assert_includes error.message, 'fr-FR'
    assert_empty @api.writes
  end

  def test_resume_only_submits_a_draft_with_no_other_items
    uploaded
    @data['version'] = [current('READY_FOR_REVIEW', '31', '1.0.2')]
    @data['reviewSubmissions/ours/items'] << related('appStoreVersion', 'other')
    assert_raises(RuntimeError) { @release.submit('1.0.2', 'Notes') }
    assert_empty @api.writes

    @data['reviewSubmissions/ours/items'].pop
    @release.submit('1.0.2', 'Notes')
    assert_equal [['reviewSubmissions', 'ours', { submitted: true }]], @api.writes
  end
end

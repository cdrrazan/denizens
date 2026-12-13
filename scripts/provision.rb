#!/usr/bin/env ruby
# frozen_string_literal: true

# Provisions Cloudflare DNS for merged denizens claims.
#
# Runs on push to main. Diffs the merge, then for each changed domains/*.json:
#   - added/modified -> reconcile DNS records for <name>.devis.im idempotently
#     (look up by name, delete stale, create missing, patch proxied). Honors `proxied`.
#   - deleted        -> tear down all DNS records for the name + any matching
#     name@devis.im email routing rule.
#   - email.enabled on an added file -> post a "submit your forwarding address"
#     comment on the PR linking to EMAIL_FORM_URL (skipped if the var is unset).
#
# URL records are deferred (logged + skipped) — Cloudflare has no native URL DNS
# type; redirect support lands in a follow-up.
#
# Failure isolation: one bad file is logged and recorded but does not stop the
# batch. Exits non-zero if any file errored. Never logs the token or any
# forwarding address (only the public name@devis.im alias).
#
# Env:
#   CF_API_TOKEN, CF_ZONE_ID         Cloudflare credentials (GitHub Secrets)
#   ZONE_NAME                        apex zone, default "devis.im"
#   BEFORE_SHA, AFTER_SHA            push range to diff
#   REPO, GH_TOKEN, EMAIL_FORM_URL   for finding the PR + posting the email comment

require "json"
require "net/http"
require "uri"

# Reconciles Cloudflare DNS (and, on release, email routing) with the
# domains/*.json files changed by a push to main.
#
# @example Run as the provisioning workflow does
#   CF_API_TOKEN=... CF_ZONE_ID=... BEFORE_SHA=abc123 AFTER_SHA=def456 \
#     ruby scripts/provision.rb
class Provisioner
  CF_API = "https://api.cloudflare.com/client/v4"
  GH_API = "https://api.github.com"
  # GitHub sends this as BEFORE_SHA when a branch is first pushed, so there is
  # no base to diff against.
  ZERO_SHA = "0000000000000000000000000000000000000000"
  # Record types Cloudflare can proxy; `proxied` is forced to false for the rest (TXT).
  PROXIABLE = %w[CNAME A AAAA].freeze

  # Credentials are read later, in {#run}, so the diff and mapping logic can be
  # exercised without them.
  #
  # @param env [Hash{String => String}] config described in the file header;
  #   injectable for specs
  # @example
  #   Provisioner.new(env: {"BEFORE_SHA" => "abc123", "AFTER_SHA" => "def456"}).changed_domain_files
  def initialize(env: ENV)
    @env = env
    @zone_name = env["ZONE_NAME"] || "devis.im"
    @before = env["BEFORE_SHA"].to_s
    @after = env["AFTER_SHA"].to_s.empty? ? "HEAD" : env["AFTER_SHA"]
  end

  # CLI entrypoint: validates credentials, then provisions.
  #
  # @return [Integer] process exit code: 0 if every file provisioned, 1 if any failed
  # @raise [RuntimeError] if CF_API_TOKEN or CF_ZONE_ID is missing
  def run
    @token = require_env("CF_API_TOKEN")
    @zone_id = require_env("CF_ZONE_ID")
    provision
  end

  # --- diff ----------------------------------------------------------------

  # List the claim files changed between BEFORE_SHA and AFTER_SHA. Copies
  # count as additions; the example template and non-JSON files are ignored.
  #
  # @return [Array<Hash{String => String}>] +{"path", "status", "name"}+ rows,
  #   where status is "added", "modified" or "deleted"
  def changed_domain_files
    lines =
      if @before.empty? || @before == ZERO_SHA
        # New branch / unknown base: treat every domain file as added.
        `git ls-tree -r --name-only #{@after} domains/`.lines.map { |l| "A\t#{l.strip}" }
      else
        # --no-renames: each domains/<name>.json is its own claim. A delete+add of
        # identical content must stay two events (D + A), never collapse to a rename.
        `git diff --no-renames --name-status #{@before} #{@after} -- domains/`.lines
      end

    lines.filter_map do |line|
      line = line.strip
      next if line.empty?

      parts = line.split("\t")
      code = parts[0][0]
      path = parts.last
      next unless path.end_with?(".json")
      next if path == "domains/example.json"

      status = case code
      when "A", "C" then "added"
      when "M", "R" then "modified"
      when "D" then "deleted"
      end
      next unless status

      {"path" => path, "status" => status, "name" => path.sub(%r{\Adomains/}, "").sub(/\.json\z/, "")}
    end
  end

  # --- desired-state mapping ----------------------------------------------

  # Map a claim's `record` object to the Cloudflare DNS records it should
  # produce. TTL 1 is Cloudflare's "automatic". URL records are logged and skipped.
  #
  # @param name [String] claimed name (the subdomain label)
  # @param record [Hash] the claim's `record` object
  # @param proxied [Boolean, nil] the claim's `proxied` flag; ignored for TXT
  # @return [Array<Hash{String => Object}>] Cloudflare DNS record payloads
  def desired_records(name, record, proxied)
    fqdn = "#{name}.#{@zone_name}"
    recs = []
    add = lambda do |type, content, can_proxy|
      recs << {"type" => type, "name" => fqdn, "content" => content, "proxied" => (can_proxy ? !!proxied : false), "ttl" => 1}
    end

    add.call("CNAME", record["CNAME"], true) if record.key?("CNAME")
    record["A"].each { |ip| add.call("A", ip, true) } if record["A"].is_a?(Array)
    record["AAAA"].each { |ip| add.call("AAAA", ip, true) } if record["AAAA"].is_a?(Array)
    if record.key?("TXT")
      vals = record["TXT"].is_a?(Array) ? record["TXT"] : [record["TXT"]]
      vals.each { |v| add.call("TXT", v, false) }
    end
    log "  · URL record for #{fqdn} deferred (redirect support not yet implemented) — skipped" if record.key?("URL")
    recs
  end

  # Records match on type + content only; `proxied` drift is fixed with a PATCH
  # instead of a delete and recreate.
  #
  # @param existing [Hash] record as returned by Cloudflare
  # @param desired [Hash] payload from {#desired_records}
  # @return [Boolean]
  def same_record?(existing, desired)
    existing["type"] == desired["type"] && existing["content"] == desired["content"]
  end

  # --- operations ----------------------------------------------------------

  # Fetch the existing DNS records (any type) for one hostname.
  #
  # @param fqdn [String] fully-qualified name, e.g. "name.devis.im"
  # @return [Array<Hash>] matching records (first 100)
  # @raise [RuntimeError] on a Cloudflare API error
  def list_by_name(fqdn)
    cf(:get, "/zones/#{@zone_id}/dns_records?name=#{URI.encode_www_form_component(fqdn)}&per_page=100")
  end

  # Bring one name's DNS records in line with its claim file: delete stale
  # records, create missing ones, and patch `proxied` where it drifted. Safe to
  # re-run; an up-to-date name causes no writes.
  #
  # @param name [String] claimed name
  # @param data [Hash] parsed claim file
  # @return [void]
  # @raise [RuntimeError] on a Cloudflare API error
  def reconcile(name, data)
    fqdn = "#{name}.#{@zone_name}"
    desired = desired_records(name, data["record"] || {}, data["proxied"])
    existing = list_by_name(fqdn)

    # Delete stale first (also resolves CNAME-vs-other-type conflicts before create).
    existing.reject { |e| desired.any? { |d| same_record?(e, d) } }.each do |e|
      cf(:delete, "/zones/#{@zone_id}/dns_records/#{e["id"]}")
      log "  − deleted stale #{e["type"]} #{fqdn}"
    end

    desired.each do |d|
      match = existing.find { |e| same_record?(e, d) }
      if match.nil?
        cf(:post, "/zones/#{@zone_id}/dns_records", d)
        log "  + created #{d["type"]} #{fqdn}#{" (proxied=#{d["proxied"]})" if PROXIABLE.include?(d["type"])}"
      elsif PROXIABLE.include?(d["type"]) && match["proxied"] != d["proxied"]
        cf(:patch, "/zones/#{@zone_id}/dns_records/#{match["id"]}", {"proxied" => d["proxied"]})
        log "  ~ updated #{d["type"]} #{fqdn} (proxied -> #{d["proxied"]})"
      else
        log "  = unchanged #{d["type"]} #{fqdn}"
      end
    end
  end

  # Remove every DNS record for a released name, then its email routing rule if
  # one exists. A routing-rule failure is logged rather than raised, so a DNS
  # teardown that succeeded is not reported as failed.
  #
  # @param name [String] released name
  # @return [void]
  # @raise [RuntimeError] if a DNS lookup or delete fails
  def teardown(name)
    fqdn = "#{name}.#{@zone_name}"
    list_by_name(fqdn).each do |e|
      cf(:delete, "/zones/#{@zone_id}/dns_records/#{e["id"]}")
      log "  − deleted #{e["type"]} #{fqdn}"
    end

    alias_addr = "#{name}@#{@zone_name}"
    begin
      rules = cf(:get, "/zones/#{@zone_id}/email/routing/rules?per_page=100")
      rule = (rules || []).find { |r| (r["matchers"] || []).any? { |m| m["field"] == "to" && m["value"] == alias_addr } }
      if rule
        cf(:delete, "/zones/#{@zone_id}/email/routing/rules/#{rule["tag"] || rule["id"]}")
        log "  − deleted email routing rule for #{alias_addr}"
      end
    rescue => e
      log "  ! could not check/remove routing rule for #{alias_addr}: #{e.message}"
    end
  end

  # --- email-setup comment -------------------------------------------------

  # Post one "finish your email setup" comment per newly claimed, email-enabled
  # name on the merged PR. Skips with a log line when EMAIL_FORM_URL, REPO or
  # GH_TOKEN is unset, or when the PR can't be found.
  #
  # @param names [Array<String>] claimed names with email enabled
  # @return [void]
  def comment_email_setup(names)
    return if names.empty?

    form_url = @env["EMAIL_FORM_URL"].to_s
    if form_url.empty?
      log "EMAIL_FORM_URL not set — skipping email-setup comment."
      return
    end
    repo = @env["REPO"].to_s
    if repo.empty? || @env["GH_TOKEN"].to_s.empty?
      log "REPO/GH_TOKEN not set — skipping email-setup comment."
      return
    end

    pr = find_pr_number(repo)
    if pr.nil?
      log "No PR associated with #{@after} — cannot post email-setup comment."
      return
    end

    names.each do |name|
      link = "#{form_url}?name=#{URI.encode_www_form_component(name)}"
      # QR encodes only the public form link (name is public). No secret/email.
      qr = "https://api.qrserver.com/v1/create-qr-code/" \
           "?size=200x200&margin=8&data=#{URI.encode_www_form_component(link)}"
      body = "<!-- denizens-email-setup -->\n" \
             "### 📨 Set up `#{name}@devis.im` forwarding\n\n" \
             "Your subdomain is live! To finish email forwarding:\n\n" \
             "1. Open the private form: #{link}\n" \
             "2. **Verify with GitHub** — a popup confirms this name is yours " \
             "(you can only forward a name your own account claimed).\n" \
             "3. Enter the inbox to forward to. Cloudflare emails it a verification " \
             "link — click it to activate forwarding.\n\n" \
             "**On your phone?** Scan to open the form there:\n\n" \
             "[![Scan to open the email-setup form](#{qr})](#{link})\n\n" \
             "Your forwarding address is sent privately and is **never** stored in " \
             "this repo. Never post it in a PR or comment."
      gh(:post, "/repos/#{repo}/issues/#{pr}/comments", {body: body})
      log "  ✉ posted email-setup comment for #{name}"
    end
  end

  # Resolve the merged PR for @after. The "associated pulls" endpoint is empty
  # for a merge commit, so fall back to the merge-commit message (Merge pull
  # request #N / squash "(#N)") and finally to a recently-merged PR whose
  # merge_commit_sha matches.
  #
  # @param repo [String] "owner/repo"
  # @return [Integer, nil] the PR number, or nil if no strategy finds it
  def find_pr_number(repo)
    _, prs = gh(:get, "/repos/#{repo}/commits/#{@after}/pulls")
    return prs.first["number"] if prs.is_a?(Array) && !prs.empty?

    _, commit = gh(:get, "/repos/#{repo}/commits/#{@after}")
    if commit.is_a?(Hash)
      msg = commit.dig("commit", "message").to_s
      m = msg.match(/Merge pull request #(\d+)/) || msg.match(/\(#(\d+)\)/)
      return m[1].to_i if m
    end

    _, list = gh(:get, "/repos/#{repo}/pulls?state=closed&sort=updated&direction=desc&per_page=30")
    if list.is_a?(Array)
      hit = list.find { |p| p["merge_commit_sha"] == @after }
      return hit["number"] if hit
    end

    nil
  end

  # --- batch ---------------------------------------------------------------

  # Provision every changed claim file. Each file is isolated: an error is
  # printed and the batch moves on, so one bad claim can't block the others.
  #
  # @return [Integer] 0 if every file succeeded (or nothing changed), 1 otherwise
  def provision
    files = changed_domain_files
    if files.empty?
      log "No domain changes to provision."
      return 0
    end

    email_comments = []
    failures = []

    files.each do |f|
      log "\n▶ #{f["status"]}: #{f["name"]}"
      begin
        if f["status"] == "deleted"
          teardown(f["name"])
          next
        end
        data = JSON.parse(File.read(f["path"]))
        reconcile(f["name"], data)
        email_comments << f["name"] if f["status"] == "added" && data.dig("email", "enabled") == true
      rescue => e
        warn "  ✗ #{f["name"]}: #{e.message}"
        failures << f["name"]
      end
    end

    comment_email_setup(email_comments)

    log "\nDone. #{files.length - failures.length}/#{files.length} provisioned" \
        "#{", failed: #{failures.join(", ")}" unless failures.empty?}"
    failures.empty? ? 0 : 1
  end

  # --- HTTP ----------------------------------------------------------------

  # Call the Cloudflare API and unwrap its `result`.
  #
  # @param method [Symbol] :get, :post, :patch or :delete
  # @param path [String] API path starting with "/"
  # @param body [Hash, nil] JSON payload
  # @return [Object] the response's `result` (Hash or Array)
  # @raise [RuntimeError] on a non-2xx status or `success: false`; the message
  #   carries Cloudflare's error codes, never the token
  def cf(method, path, body = nil)
    json = http_json(URI("#{CF_API}#{path}"), method, body) { |req| req["Authorization"] = "Bearer #{@token}" }
    res_code, parsed = json
    unless res_code.between?(200, 299) && parsed && parsed["success"] != false
      errs = ((parsed && parsed["errors"]) || []).map { |e| "#{e["code"]}: #{e["message"]}" }.join("; ")
      raise "Cloudflare #{method.upcase} #{path} -> #{res_code} #{errs.empty? ? "unknown error" : errs}"
    end
    parsed["result"]
  end

  # Call the GitHub REST API. HTTP error statuses do not raise; the status is
  # returned for the caller to inspect.
  #
  # @param method [Symbol] :get or :post (any verb {#http_json} supports)
  # @param path [String] API path starting with "/"
  # @param body [Hash, nil] JSON payload
  # @return [Array(Integer, Object)] HTTP status and parsed JSON body (nil if not JSON)
  def gh(method, path, body = nil)
    http_json(URI("#{GH_API}#{path}"), method, body) do |req|
      req["Authorization"] = "Bearer #{@env["GH_TOKEN"]}"
      req["Accept"] = "application/vnd.github+json"
      req["X-GitHub-Api-Version"] = "2022-11-28"
    end
  end

  private

  # Send a JSON request over HTTPS and parse the JSON response.
  #
  # @param uri [URI::HTTPS] full request URL
  # @param method [Symbol] :get, :post, :patch or :delete
  # @param body [Hash, nil] payload, serialised as JSON when present
  # @yieldparam req [Net::HTTPRequest] the request, so the caller can add auth headers
  # @return [Array(Integer, Object)] HTTP status and parsed body (nil if not JSON)
  # @raise [KeyError] for an unsupported method
  def http_json(uri, method, body)
    http = Net::HTTP.new(uri.host, uri.port)
    http.use_ssl = true
    klass = {get: Net::HTTP::Get, post: Net::HTTP::Post, patch: Net::HTTP::Patch, delete: Net::HTTP::Delete}.fetch(method)
    req = klass.new(uri)
    req["Content-Type"] = "application/json"
    yield req if block_given?
    req.body = body.to_json if body
    res = http.request(req)
    [res.code.to_i, begin
      JSON.parse(res.body)
    rescue
      nil
    end]
  end

  # @param key [String] environment variable name
  # @return [String] its non-empty value
  # @raise [RuntimeError] if the variable is unset or empty
  def require_env(key)
    v = @env[key]
    raise "Missing required env: #{key}" if v.nil? || v.empty?

    v
  end

  # Write a progress line to stdout (the Actions log).
  #
  # @param msg [String]
  # @return [void]
  def log(msg)
    puts msg
  end
end

# Only run when executed directly, so specs can load the class. Errors that
# escape (e.g. missing credentials) exit 1 with a one-line message.
if $PROGRAM_NAME == __FILE__
  begin
    exit Provisioner.new.run
  rescue => e
    warn "Fatal: #{e.message}"
    exit 1
  end
end

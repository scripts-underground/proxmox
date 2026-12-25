require 'open3'

# The one answer to "which repository is this build published from". The website
# catalogue and the agent artifacts must send people to the same scripts.
module PublicationRepository
  UPSTREAM = %w[scripts-underground proxmox].freeze
  NAME = %r{\A([A-Za-z0-9._-]+)/([A-Za-z0-9._-]+)\z}

  def self.resolve(root, env: ENV)
    %w[GITHUB_REPOSITORY PAGES_REPO_NWO].each do |key|
      value = env[key].to_s
      next if value.empty?
      match = NAME.match(value) or raise ArgumentError, "#{key} must be owner/repository, got #{value.inspect}"
      return match.captures
    end
    url, status = Open3.capture2('git', '-C', root, 'remote', 'get-url', 'origin', err: File::NULL)
    (status.success? && from_url(url.strip)) || UPSTREAM
  end

  def self.from_url(url)
    match = %r{[:/]([A-Za-z0-9._-]+)/([A-Za-z0-9._-]+?)(?:\.git)?/?\z}.match(url)
    match&.captures
  end

  def self.expand(template, repository)
    owner, repo = repository
    template.gsub('{owner}', owner).gsub('{repo}', repo)
  end
end

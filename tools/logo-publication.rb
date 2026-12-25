require 'open3'

# Which logos a build has to check, and which pages use a logo that was renamed.
module LogoPublication
  LOGOS_DIR = 'assets/logos'.freeze
  PAGES = '{_lxc,_addon,_pve,_vm}/*.md'.freeze

  # Pull requests compare with their base branch, pushes with the previous commit.
  def self.base(env: ENV)
    branch = env['GITHUB_BASE_REF'].to_s
    branch.empty? ? 'HEAD^1' : "origin/#{branch}"
  end

  # Committed and uncommitted changes plus files fetched by this build. A failed
  # Git query raises, because an empty list would silently skip every check.
  def self.changed(root, base)
    diff = git(root, 'diff', '--name-only', '-z', '--diff-filter=d', base, '--', LOGOS_DIR)
    fresh = git(root, 'ls-files', '-z', '--others', '--exclude-standard', '--', LOGOS_DIR)
    (diff.split("\0") + fresh.split("\0")).uniq.sort.select { |path| File.file?(File.join(root, path)) }
  end

  def self.git(root, *args)
    out, err, status = Open3.capture3('git', '-C', root, *args)
    raise "git #{args.first} failed: #{err.strip}" unless status.success?
    out
  end

  # Point every page at the converted file. Returns the pages that changed.
  def self.rename(root, old_path, new_path)
    pattern = /^(logo:[ \t]*)(["']?)#{Regexp.escape("/#{old_path}")}\2[ \t]*$/
    Dir.glob(File.join(root, PAGES)).sort.select do |page|
      content = File.read(page)
      front_matter = content[/\A---\n.*?^---$/m] or next
      updated = front_matter.sub(pattern) { "#{$1}/#{new_path}" }
      next if updated == front_matter
      File.write(page, updated + content.delete_prefix(front_matter))
    end
  end

  # Pages whose own logo file is missing; the site shows initials for these.
  def self.missing(root)
    Dir.glob(File.join(root, PAGES)).sort.select do |page|
      logo = File.read(page)[/^logo:[ \t]*["']?(\/#{LOGOS_DIR}\/[^"'\s]+)/, 1]
      logo && !File.file?(File.join(root, logo))
    end.map { |page| page.delete_prefix("#{root}/") }
  end
end

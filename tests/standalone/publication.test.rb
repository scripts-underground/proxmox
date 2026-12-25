#!/usr/bin/env ruby
# Repository identity, logo selection and logo references used by the site build.
require 'fileutils'
require 'tmpdir'
require_relative '../../tools/logo-publication'
require_relative '../../tools/publication-repository'

def check(actual, expected, message)
  abort "FAIL #{message}: expected #{expected.inspect}, got #{actual.inspect}" unless actual == expected
  puts "PASS #{message}"
end

def rejects(message)
  yield
rescue ArgumentError, RuntimeError
  puts "PASS #{message}"
else
  abort "FAIL #{message}: accepted"
end

def git(root, *args)
  LogoPublication.git(root, '-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid', '-c', 'commit.gpgsign=false', *args)
end

def write(root, path, content)
  FileUtils.mkdir_p(File.dirname(File.join(root, path)))
  File.write(File.join(root, path), content)
end

Dir.mktmpdir('publication-') do |root|
  repository = PublicationRepository
  git(root, 'init', '--quiet')
  check(repository.resolve(root, env: {}), %w[scripts-underground proxmox], 'no identity falls back to upstream')
  git(root, 'remote', 'add', 'origin', 'git@github.com:someone/fork.git')
  check(repository.resolve(root, env: {}), %w[someone fork], 'local checkout uses its origin')
  check(repository.resolve(root, env: {'PAGES_REPO_NWO' => 'pages/site'}), %w[pages site], 'pages identity')
  check(repository.resolve(root, env: {'GITHUB_REPOSITORY' => 'ci/fork', 'PAGES_REPO_NWO' => 'pages/site'}), %w[ci fork], 'CI identity wins')
  rejects('malformed identity is an error') { repository.resolve(root, env: {'GITHUB_REPOSITORY' => 'not a repository'}) }
  check(repository.from_url('https://github.com/owner/name.with.dots'), %w[owner name.with.dots], 'HTTPS origin without suffix')
  check(repository.expand('https://raw.example/{owner}/{repo}/main', %w[a b]), 'https://raw.example/a/b/main', 'mirror template')

  logos = LogoPublication
  write(root, 'assets/logos/kept.webp', 'kept')
  write(root, 'assets/logos/removed.webp', 'removed')
  git(root, 'add', '.')
  git(root, 'commit', '--quiet', '-m', 'base')
  git(root, 'branch', 'base')
  write(root, 'assets/logos/committed logo.png', 'committed')
  git(root, 'rm', '--quiet', 'assets/logos/removed.webp')
  git(root, 'add', '.')
  git(root, 'commit', '--quiet', '-m', 'change')
  write(root, 'assets/logos/fetched.webp', 'fetched')
  changed = ['assets/logos/committed logo.png', 'assets/logos/fetched.webp']
  check(logos.changed(root, 'base'), changed, 'pull request checks committed and fetched logos')
  check(logos.changed(root, logos.base(env: {})), changed, 'main checks the pushed commit too')
  check(logos.base(env: {'GITHUB_BASE_REF' => 'main'}), 'origin/main', 'pull request base')
  rejects('a failed Git query is an error') { logos.changed(root, 'origin/absent') }

  page = "---\nslug: one\nlogo: %s\ntitle: \u00dcn\u00efcode\n---\n\nlogo: /assets/logos/one.png\n"
  write(root, '_lxc/one.md', format(page, '/assets/logos/one.png'))
  write(root, '_addon/one.md', format(page, '"/assets/logos/one.png"'))
  write(root, '_vm/other.md', format(page, '/assets/logos/one.png.webp'))
  changed_pages = logos.rename(root, 'assets/logos/one.png', 'assets/logos/one.webp').map { |path| path.delete_prefix("#{root}/") }
  check(changed_pages, %w[_addon/one.md _lxc/one.md], 'every page using the logo is updated')
  check(File.read(File.join(root, '_addon/one.md')), format(page, '/assets/logos/one.webp'), 'only the logo field changes')
  write(root, 'assets/logos/one.webp', 'converted')
  check(logos.missing(root), %w[_vm/other.md], 'missing local logos are reported')
end

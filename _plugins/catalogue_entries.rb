# Some slugs exist both as an LXC and as an addon, so catalogue data belongs to
# a collection and a slug. A page never borrows the entry of another collection.
module CatalogueEntries
  # Exposed as page data so templates read them like cpu, ram and disk. The dates
  # let server-rendered cards sort the way the hydrated grid does.
  FIELDS = %w[pinned_commit has_pinned_commit git_repo has_git_repo git_branch has_git_branch
              git_tag has_git_tag updated_at created_at].freeze

  def self.index(scripts)
    scripts.to_h { |entry| [[entry['type'], entry['slug']], entry] }
  end

  def self.page_data(entries, collection, slug)
    entries[[collection, slug]]&.slice(*FIELDS)
  end
end

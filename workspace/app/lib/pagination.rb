# frozen_string_literal: true

# Page slicing for catalog and order listings. Callers pass the full
# filtered collection; the result carries rows plus the metadata the
# HTML and JSON adapters render identically.
module Pagination
  DEFAULT_PER_PAGE = 25
  MAX_PER_PAGE = 100

  Page = Struct.new(:rows, :page, :per_page, :total_rows, :total_pages, keyword_init: true) do
    def first_page?
      page <= 1
    end

    def last_page?
      page >= total_pages
    end

    def next_page
      last_page? ? nil : page + 1
    end

    def previous_page
      first_page? ? nil : page - 1
    end

    def metadata
      {
        "page" => page, "per_page" => per_page,
        "total_rows" => total_rows, "total_pages" => total_pages,
        "next_page" => next_page, "previous_page" => previous_page
      }
    end
  end

  def self.paginate(rows, page: 1, per_page: DEFAULT_PER_PAGE)
    safe_per_page = [[per_page.to_i, 1].max, MAX_PER_PAGE].min
    safe_per_page = DEFAULT_PER_PAGE if safe_per_page.zero?
    total = rows.size
    total_pages = [(total.to_f / safe_per_page).ceil, 1].max
    safe_page = [[page.to_i, 1].max, total_pages].min
    offset = (safe_page - 1) * safe_per_page
    Page.new(
      rows: rows.slice(offset, safe_per_page) || [],
      page: safe_page, per_page: safe_per_page,
      total_rows: total, total_pages: total_pages
    )
  end

  def self.offset_for(page, per_page)
    ([page.to_i, 1].max - 1) * per_page.to_i
  end

  def self.page_count(total_rows, per_page)
    return 1 if total_rows.zero?

    (total_rows.to_f / per_page).ceil
  end

  def self.clamp_page(page, total_rows, per_page)
    [[page.to_i, 1].max, page_count(total_rows, per_page)].min
  end
end

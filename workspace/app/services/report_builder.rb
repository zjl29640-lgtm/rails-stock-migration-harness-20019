# frozen_string_literal: true

# Operations reports assembled from catalog, lots, orders, and
# suppliers. Figures reuse the order helper totals so report rows
# reconcile with the order pages.
class ReportBuilder
  def initialize(store)
    @store = store
    @catalog = PartCatalog.new(store)
    @lots = LotInventory.new(store)
    @orders = OrderQuery.new(store)
    @suppliers = SupplierDirectory.new(store)
    @helper = OrdersHelper.new
  end

  def stock_valuation
    rows = @catalog.all.map do |part|
      {
        sku: part[:sku], on_hand: part[:on_hand],
        unit_cost_cents: part.fetch(:unit_cost_cents, 0),
        value_cents: part[:on_hand] * part.fetch(:unit_cost_cents, 0)
      }
    end
    {
      rows: rows, total_cents: rows.sum { |row| row[:value_cents] },
      total_label: MoneyFormatter.format(rows.sum { |row| row[:value_cents] })
    }
  end

  def order_status_summary
    {
      "by_code" => @orders.status_code_counts.transform_keys(&:to_s),
      "orders" => @orders.all.size,
      "revenue_cents" => @orders.revenue_cents,
      "revenue_label" => MoneyFormatter.format(@orders.revenue_cents),
      "average_order_cents" => @orders.average_order_cents,
      "customers" => @orders.customers
    }
  end

  def expiry_risk(today, window_days = 90)
    rows = @lots.expiring_within(today, window_days)
    {
      "window_days" => window_days, "rows" => rows,
      "units_at_risk" => rows.sum { |row| row[:quantity] },
      "expired_units" => @lots.expired_lots(today).sum { |row| row[:quantity] },
      "buckets" => @lots.expiry_buckets(today)
    }
  end

  def supplier_report
    @suppliers.summary
  end

  def zone_report
    InventoryQuery.new(@store).zone_totals.transform_keys(&:to_s)
  end

  def reconciliation_report
    rows = @lots.reconcile_all
    {
      "balanced_skus" => rows.count { |row| row[:balanced] },
      "unbalanced_skus" => rows.reject { |row| row[:balanced] }
                                .map { |row| row[:sku] },
      "rows" => rows
    }
  end

  def daily_board(today)
    {
      "catalog" => @catalog.summary,
      "orders" => order_status_summary,
      "expiry" => expiry_risk(today),
      "suppliers" => supplier_report,
      "zones" => zone_report,
      "reconciliation" => reconciliation_report,
      "audit" => AuditTrail.new(@store).summary,
      "outbox" => NotificationOutbox.new(@store).summary
    }
  end

  def csv_rows
    header = %w[sku on_hand zone supplier_ref valuation_cents]
    body = @catalog.all.map do |part|
      [part[:sku], part[:on_hand], part[:zone], part[:supplier_ref],
       part[:on_hand] * part.fetch(:unit_cost_cents, 0)]
    end
    [header] + body
  end

  def csv_text
    csv_rows.map { |row| row.join(",") }.join("\n") + "\n"
  end
end

-- The PowerSync Cloud instance connects as the database user its dashboard
-- created, not powersync_role, so that user needs read access to the
-- synced tables (replication reads them for the initial copy).
grant usage on schema public to powersync_92bd45b811ac5e7ce5369b10;
grant select on public.local_audit_log, public.local_cash_collections, public.local_customers, public.local_expense_categories, public.local_expenses, public.local_loyalty_ledger, public.local_loyalty_rewards, public.local_payment_components, public.local_payments, public.local_prepaid_package_purchases, public.local_prepaid_package_usage, public.local_prepaid_packages, public.local_prepaid_wallet_ledger, public.local_users, public.local_vehicles, public.local_wash_extras, public.local_wash_order_items, public.local_wash_orders, public.local_wash_services, public.local_wash_status_history to powersync_92bd45b811ac5e7ce5369b10;

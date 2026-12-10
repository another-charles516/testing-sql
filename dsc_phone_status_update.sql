-- DSC phone status update: set phones on debtor status 126/168 accounts to S (Debt Settlement Company)
-- Skips phones already in X (Do Not Call), D (Disconnected), W (Wrong Number) or S
-- SQL Anywhere (Debtmaster Database Maintenance / dbisql). Run in order, commit after each step.

-- 1. Preview: phones the update will change
select count(*) from dm.dbtrphon where coalesce(status,'') not in ('X','D','W','S') and debtor_id in (select debtor_id from dm.dbtr where status_code in ('126','168'));

-- 2. Backup: affected phone records (change the date in the table name on each run)
select * into dm.dbtrphon_bak_20261210 from dm.dbtrphon where 1 = 0;

insert into dm.dbtrphon_bak_20261210 select * from dm.dbtrphon where coalesce(status,'') not in ('X','D','W','S') and debtor_id in (select debtor_id from dm.dbtr where status_code in ('126','168'));

commit;

-- 3. Update: set phones to S
update dm.dbtrphon set status = 'S' where coalesce(status,'') not in ('X','D','W','S') and debtor_id in (select debtor_id from dm.dbtr where status_code in ('126','168'));

commit;

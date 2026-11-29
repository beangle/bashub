-- 端点名不再参与健康口径。若 20261128-04 的早期草稿已经建出 endpoint 列，这里删除；
-- 全新库由 20261128-04 直接建无此列的表，本迁移是 no-op。
begin;
alter table bas.mon_endpoint_health drop column if exists endpoint;
commit;

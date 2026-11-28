-- 引擎定义不再归属某个 Project：farm 通过 engine_id 引用即可，删除遗留 project_id。
begin;
alter table bas.cfg_engines drop column if exists project_id;
commit;

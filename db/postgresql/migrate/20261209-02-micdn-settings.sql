-- 项目级 Micdn 设置：仓库能力开关、仓库上游（devRoot + 正式版 remotes）、仓库鉴权、
-- Blob 上传上限与清理策略。一份 Project 一份；节点配置只保留 listen。
-- 取值来源：同一 Project 里 id 最小的那份配置（此前各配置写的正是同一套值）。

create table bas.cfg_micdn_settings (
  project_id bigint not null,
  config jsonb not null
);

alter table bas.cfg_micdn_settings add constraint pk_cfg_micdn_settings primary key (project_id);
alter table bas.cfg_micdn_settings add constraint fk_cfg_micdn_settings_project
  foreign key (project_id) references bas.cfg_projects (id);

comment on table bas.cfg_micdn_settings is 'Project 的 Micdn 项目级共享设置';
comment on column bas.cfg_micdn_settings.project_id is 'Project ID';
comment on column bas.cfg_micdn_settings.config is '仓库能力开关、仓库上游与鉴权、Blob 与清理设置(JSON)';

insert into bas.cfg_micdn_settings (project_id, config)
select distinct on (c.project_id)
  c.project_id,
  jsonb_build_object(
    'devRoot', coalesce(c.config->'devRoot', '""'::jsonb),
    'maven', coalesce(c.config->'maven', '{"remotes": []}'::jsonb),
    'npm', coalesce(c.config->'npm', '{"remotes": []}'::jsonb),
    'auth', coalesce(c.config->'auth',
      '{"publishKey": "", "downloadKey": "", "maxSize": "64M"}'::jsonb),
    'blob', coalesce(c.config->'blob', '{"maxSize": "100M"}'::jsonb),
    'prune', coalesce(c.config->'prune',
      '{"at": "03:30", "npmDevKeep": 1, "mavenSnapshotKeep": 1}'::jsonb),
    'capabilities', jsonb_build_object(
      'maven', coalesce((c.config->'capabilities'->>'maven')::boolean, true),
      'npm', coalesce((c.config->'capabilities'->>'npm')::boolean, true),
      'native', coalesce((c.config->'capabilities'->>'native')::boolean, true)
    )
  )
from bas.cfg_micdn_configs c
order by c.project_id, c.id;

-- 节点配置收敛为 listen；仓库能力在项目级设置，static/www 由绑定的组件决定，
-- Blob 由 Project key 决定，旧的节点能力开关一并丢弃。
update bas.cfg_micdn_configs
set config = jsonb_build_object(
    'listen', coalesce(config->'listen', '"0.0.0.0:8888"'::jsonb)
  );

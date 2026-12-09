-- 一个 Project 可以有多个 Micdn 部署配置；每个配置按节点 IP 定义，并绑定一个或多个 endpoint。
-- 旧项目级单例迁移为一条配置：hosts 取原 config.servers[].host，endpoint_ids 取项目当前全部 endpoint。

create table bas.cfg_micdn_configs (
  id bigint not null,
  project_id bigint not null,
  hosts jsonb default '[]' not null,
  endpoint_ids jsonb default '[]' not null,
  config jsonb not null,
  components jsonb default '[]' not null
);

insert into bas.cfg_micdn_configs (id, project_id, hosts, endpoint_ids, config, components)
select
  row_number() over (order by m.project_id),
  m.project_id,
  case
    when jsonb_typeof(m.config->'servers') = 'array' then
      coalesce((
        select jsonb_agg(server->>'host' order by server->>'host')
        from jsonb_array_elements(m.config->'servers') as server
        where nullif(server->>'host', '') is not null
      ), '[]'::jsonb)
    else '[]'::jsonb
  end,
  coalesce((
    select jsonb_agg(e.id::text order by e.id)
    from bas.cfg_endpoints e
    where e.project_id = m.project_id
  ), '[]'::jsonb),
  m.config - 'servers',
  m.components
from bas.cfg_project_micdn m;

drop table bas.cfg_project_micdn;

alter table bas.cfg_micdn_configs add constraint pk_cfg_micdn_configs primary key (id);
alter table bas.cfg_micdn_configs add constraint fk_cfg_micdn_configs_project foreign key (project_id) references bas.cfg_projects (id);
create index idx_cfg_micdn_configs_project on bas.cfg_micdn_configs (project_id);

comment on table bas.cfg_micdn_configs is 'Project 的 Micdn 部署配置';
comment on column bas.cfg_micdn_configs.id is '配置 ID';
comment on column bas.cfg_micdn_configs.project_id is 'Project ID';
comment on column bas.cfg_micdn_configs.hosts is 'Micdn 节点局域网 IP 数组';
comment on column bas.cfg_micdn_configs.endpoint_ids is '绑定到本配置的 endpoint ID 数组';
comment on column bas.cfg_micdn_configs.config is 'Micdn 能力配置(JSON)，不含节点地址';
comment on column bas.cfg_micdn_configs.components is 'Micdn 组件 ID 数组，按挂载名排序：["18","19"]';

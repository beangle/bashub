-- 代理端点后端健康最新快照：一个 project 的一个代理节点一行，收到 report:health.proxy 时覆盖。
begin;
create table if not exists bas.mon_endpoint_health (
  project_id bigint not null,
  agent_ip varchar(64) not null,
  endpoint varchar(255) not null,
  sampled_at timestamp with time zone not null,
  snapshot jsonb not null,
  constraint pk_mon_endpoint_health primary key (project_id, agent_ip),
  constraint fk_mon_endpoint_health_project foreign key (project_id) references bas.cfg_projects (id)
);
comment on column bas.mon_endpoint_health.project_id is 'Project ID';
comment on column bas.mon_endpoint_health.agent_ip is '代理节点 IP';
comment on column bas.mon_endpoint_health.endpoint is 'endpoint 名';
comment on column bas.mon_endpoint_health.sampled_at is '采样时刻';
comment on column bas.mon_endpoint_health.snapshot is 'report:health.proxy 快照';
comment on table bas.mon_endpoint_health is '代理端点后端健康最新快照';
commit;

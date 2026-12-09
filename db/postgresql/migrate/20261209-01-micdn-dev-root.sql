-- 开发版上游根地址统一到 config.devRoot：maven SNAPSHOT、npm 开发版、native 中心上游由它加固定后缀
-- `/maven`、`/npm`、`/native` 派生，页面只编辑根地址。
-- 旧配置把根地址存成 `maven.snapshotRemote = <根地址>/maven`，这里据此反推，并删除两个派生字段。

update bas.cfg_micdn_configs
set config = jsonb_set(
    (config #- '{maven,snapshotRemote}') #- '{npm,devRemote}',
    '{devRoot}',
    to_jsonb(rtrim(regexp_replace(coalesce(config #>> '{maven,snapshotRemote}', ''), '/+maven/?$', ''), '/')),
    true
  );

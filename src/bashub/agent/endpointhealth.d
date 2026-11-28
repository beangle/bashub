/* Copyright (C) 2026 Beangle
 *
 * This program is free software: you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation, either version 3 of the License, or
 * (at your option) any later version.
 */

module bashub.agent.endpointhealth;
/// 代理端点健康最新快照的持久层。
///
/// 只保留每个 `(project, agent_ip)` 的最后一份 `report:health.proxy`，不存历史采样：
/// 目的是 bashub 重启或节点离线后仍能显示“最后已知”，而不是做趋势。写入按 project/分钟
/// 频次（默认 300s）覆盖同一行，量可以忽略。采样时间取 bashub 收到报文的时刻。

import beangle.data.dao.pq : PGconn, close, exec, open;

import vibe.core.log : logWarn;
import vibe.data.json : Json, parseJson;

import std.conv : ConvException, to;
import std.string : strip;

/// 端点健康存储接口；测试和没有数据库的场景可以注入空实现或 null。
interface EndpointHealthStore {
  /// 写入一个代理节点的最新快照；同一 `(project, agent_ip)` 覆盖。
  void record(string projectId, string agentIp, Json snapshot);

  /// 读取该 project 的最新快照；返回 `[{ip, endpoint, sampledAt, ageSeconds, snapshot}]`。
  Json latest(string projectId);
}

/// PostgreSQL 实现：独立持有连接，避免健康写入阻塞资源 CRUD。
final class PostgresEndpointHealthStore : EndpointHealthStore {
  private PGconn* db;

  this(string connInfo) {
    db = open(connInfo);
  }

  ~this() {
    close(db);
  }

  void record(string projectId, string agentIp, Json snapshot) {
    auto pid = projectId.strip;
    auto ip = agentIp.strip;
    if (pid.length == 0 || ip.length == 0 || ip.length > 64 || snapshot.type != Json.Type.object)
      return;
    try {
      pid.to!long;
    } catch (ConvException) {
      return;
    }
    auto endpoint = snapshot["endpoint"].type == Json.Type.string
        ? snapshot["endpoint"].get!string.strip : "";
    if (endpoint.length == 0 || endpoint.length > 255)
      return;
    try {
      exec(db, "insert into bas.mon_endpoint_health (project_id, agent_ip, endpoint, sampled_at, snapshot) "
          ~ "values ($1, $2, $3, now(), $4::jsonb) "
          ~ "on conflict (project_id, agent_ip) do update set "
          ~ "endpoint = excluded.endpoint, sampled_at = excluded.sampled_at, snapshot = excluded.snapshot",
          [pid, ip, endpoint, snapshot.toString]);
    } catch (Exception e) {
      logWarn("endpoint health record failed: %s", e.msg);
    }
  }

  Json latest(string projectId) {
    auto pid = projectId.strip;
    Json[] items;
    if (pid.length == 0)
      return Json(items);
    try {
      pid.to!long;
    } catch (ConvException) {
      return Json(items);
    }
    auto sql = "select agent_ip, endpoint, "
        ~ "to_char(sampled_at, 'YYYY-MM-DD\"T\"HH24:MI:SSTZH:TZM') as sampled_at, "
        ~ "extract(epoch from (now() - sampled_at))::bigint as age_seconds, "
        ~ "snapshot::text as snapshot "
        ~ "from bas.mon_endpoint_health where project_id = $1 order by agent_ip";
    try {
      foreach (row; exec(db, sql, [pid])) {
        auto item = Json.emptyObject;
        item["ip"] = Json(row["agent_ip"].toString.strip);
        item["endpoint"] = Json(row["endpoint"].toString.strip);
        item["sampledAt"] = Json(row["sampled_at"].toString.strip);
        long age = 0;
        try
          age = row["age_seconds"].toString.strip.to!long;
        catch (Exception)
          age = 0;
        item["ageSeconds"] = Json(age);
        auto snapshotText = row["snapshot"].toString;
        item["snapshot"] = parseJson(snapshotText);
        items ~= item;
      }
    } catch (Exception e) {
      logWarn("endpoint health query failed: %s", e.msg);
    }
    return Json(items);
  }
}

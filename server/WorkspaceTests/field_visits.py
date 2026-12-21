"""Checks for field routes in the disposable PostgreSQL/HTTPS OIDC fixture."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import uuid


def run_field_checks(*, tmp, stack, cfg, psql, dsn, start_app, stop, request, eventually,
                     token, company, other_company, admin, eng, project, second_project):
    root = Path(__file__).resolve().parents[2]
    psql((root/"database/003_field_lookup_indexes.sql").read_text())
    assert psql("SELECT count(*) FROM pg_indexes WHERE indexname IN ('buildings_by_project','inspections_by_visit_time');") == "2"
    psql(f"INSERT INTO members VALUES ('{company}','{admin}','admin');")
    base=f"/api/companies/{company}/projects/{project}/buildings"
    alternate=f"/api/companies/{company}/projects/{second_project}/buildings"
    field=dict(cfg, WorkspaceAuth__VisitsEnabled="true")
    def launch(settings):
        proc,addr=start_app(tmp,dsn("inspector_runtime"),settings)
        stack.callback(stop,proc)
        return proc,addr
    def refused(settings):
        proc,_=launch(settings)
        assert proc.wait(12)!=0
    refused({"WorkspaceAuth__VisitsEnabled":"true"})
    proc,addr=launch(cfg)
    eventually(lambda:request(addr,"/health/ready")[0]==200)
    assert request(addr,base,token("admin-opaque",scope="inspector.visits"))[0]==404
    stop(proc)
    refused(field)
    psql("GRANT SELECT, INSERT ON public.buildings, public.inspections TO inspector_runtime;")
    refused(cfg)  # projects-only rejects an unnecessarily privileged role
    psql("GRANT UPDATE(visited_at) ON public.inspections TO inspector_runtime;")
    refused(field)
    psql("REVOKE UPDATE(visited_at) ON public.inspections FROM inspector_runtime;")
    psql("GRANT SELECT(file_key) ON public.drawing_revisions TO inspector_runtime;")
    refused(field)
    psql("REVOKE SELECT(file_key) ON public.drawing_revisions FROM inspector_runtime;")
    print("PASS: field opt-in, project-only isolation, refused historical writes and file-key grants")
    proc,addr=launch(field)
    eventually(lambda:request(addr,"/health/ready")[0]==200)
    def expect(code,path,who=None,body=None):
        status,data,headers=request(addr,path,who,body)
        assert status==code,(code,status,path,data)
        assert "no-store" in headers.get("Cache-Control","")
        return data
    def new_id(): return str(uuid.uuid4())
    admin_token=token("admin-opaque",scope="inspector.visits")
    engineer=token("engineer-opaque",scope="inspector.visits")
    other=token("other-opaque",scope="inspector.visits")
    expect(401,base); expect(403,base,token("admin-opaque"))
    expect(403,f"/api/companies/{company}/projects",admin_token)
    expect(404,base,other); expect(404,base.replace(company,other_company),other)
    assert expect(200,base,engineer)=={"items":[],"nextAfter":None}
    building,second=new_id(),new_id()
    bpath=base+"/"+building; name={"name":"  مبنى أ  "}
    expect(400,bpath,admin_token,{"name":" "}); expect(400,bpath,admin_token,{"name":"A\nB"})
    expect(403,bpath,engineer,name); expect(404,bpath,other,name)
    assert expect(201,bpath,admin_token,name)=={"id":building,"name":"مبنى أ"}
    assert expect(200,bpath,admin_token,{"name":"مبنى أ"})["id"]==building
    expect(409,bpath,admin_token,{"name":"Changed"}); expect(409,alternate+"/"+building,admin_token,name)
    assert expect(200,alternate,admin_token)["items"]==[]
    expect(201,base+"/"+second,admin_token,{"name":"B"})
    first=expect(200,base+"?limit=1",engineer)
    last=expect(200,base+"?limit=1&after="+first["nextAfter"],engineer)
    assert sorted([first["items"][0]["id"],last["items"][0]["id"]])==sorted([building,second])
    assert last["nextAfter"] is None
    print("PASS: company/project hierarchy, building roles, Unicode, replay/conflict and cursor paging")
    visits=bpath+"/visits"; v1,v2,v3=new_id(),new_id(),new_id()
    stamp="2026-12-21T12:34:56.123456+02:00"; utc="2026-12-21T10:34:56.123456Z"
    req={"visitedAt":stamp}
    expect(404,alternate+"/"+building+"/visits",engineer)
    expect(404,alternate+"/"+building+"/visits/"+v1,engineer,req); expect(404,visits+"/"+v1,other,req)
    assert expect(200,visits,engineer)=={"items":[],"next":None}
    for invalid in [None,"","2026-12-21","2026-12-21T12:34:56","2026-02-30T00:00:00Z",
                    "2026-12-21T12:34:56.Z","2026-12-21T12:34:56.1234567Z","2026-12-21T00:00:00+15:00"]:
        expect(400,visits+"/"+v1,engineer,{"visitedAt":invalid})
    assert psql("SELECT count(*) FROM inspections;")=="0"
    assert expect(201,visits+"/"+v1,engineer,req)=={"id":v1,"visitedAt":utc}
    assert expect(200,visits+"/"+v1,engineer,{"visitedAt":utc})=={"id":v1,"visitedAt":utc}
    expect(409,visits+"/"+v1,engineer,{"visitedAt":"2026-12-20T10:34:56Z"})
    with ThreadPoolExecutor(max_workers=6) as workers:
        codes=list(workers.map(lambda _:request(addr,visits+"/"+v2,engineer,req)[0],range(6)))
    assert sorted(codes)==[200]*5+[201],codes
    expect(201,visits+"/"+v3,admin_token,{"visitedAt":"2026-12-20T10:34:56Z"})
    first=expect(200,visits+"?limit=1",engineer); cursor=first["next"]
    assert first["items"][0]["id"]==max(v1,v2) and cursor==first["items"][0]
    last=expect(200,visits+"?limit=2&before="+cursor["visitedAt"]+"&beforeId="+cursor["id"],engineer)
    assert [x["id"] for x in last["items"]]==[min(v1,v2),v3] and last["next"] is None
    expect(400,visits+"?beforeId="+v1,engineer); expect(400,visits+"?limit=101",engineer)
    assert expect(200,base+"/"+second+"/visits",engineer)["items"]==[]
    assert psql(f"SELECT count(*) FROM inspections WHERE company_id='{company}' AND building_id='{building}';")=="3"
    print("PASS: reinspection, UTC microseconds and explicit offsets, six concurrent retries, chronological equal-time pagination")
    psql(f"DELETE FROM members WHERE company_id='{company}' AND user_id='{eng}';")
    expect(404,visits,engineer); expect(404,visits+"/"+new_id(),engineer,req)
    assert psql("SELECT count(*) FROM inspections;")=="3"
    assert psql("SELECT count(*) FROM observations;")=="0"
    print("PASS: revoked read/write, persisted inspection count and untouched observations")
    stop(proc)
    from pin_checks import run_pin_checks
    run_pin_checks(root=root, psql=psql, launch=launch, stop=stop,
                   eventually=eventually, request=request, token=token, field=field,
                   company=company, eng=eng, building=building, second_building=second,
                   project=project, other_project=second_project, visit_id=v1, second_visit=v2)

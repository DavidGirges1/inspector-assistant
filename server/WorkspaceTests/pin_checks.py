"""Synthetic opt-in pin capture, including an existing observation before the attribution migration."""
from concurrent.futures import ThreadPoolExecutor
import uuid


def run_pin_checks(*, root, psql, launch, stop, eventually, request, token, field,
                   company, eng, building, second_building, project, other_project, visit_id, second_visit):
    def newid(): return str(uuid.uuid4())
    building_path=f"/api/companies/{company}/projects/{project}/buildings/{building}"
    drawings=building_path+"/drawing-revisions"; pins=building_path+"/visits/"+visit_id+"/observations"
    d,wrong_draw,old,hidden,first,second=[newid() for _ in range(6)]
    psql(f"""
      INSERT INTO members VALUES ('{company}','{eng}','engineer');
      INSERT INTO drawing_revisions VALUES ('{company}','{building}','{d}','private/example.pdf','A-01',3),
        ('{company}','{second_building}','{wrong_draw}','private/else.pdf','B-02',2);
      INSERT INTO observations(company_id,building_id,inspection_id,id,drawing_revision_id,author_id,page,x,y,note)
        VALUES ('{company}','{building}','{visit_id}','{old}','{d}','{eng}',1,0,0,'Existing record');
    """)
    psql((root/"database/004_inspection_attribution.sql").read_text())
    psql((root/"tests/constraints.sql").read_text())
    assert psql(f"SELECT count(*) FROM inspection_authors WHERE company_id='{company}' AND user_id='{eng}';")=="1"
    psql(f"""
      INSERT INTO observations(company_id,building_id,inspection_id,id,drawing_revision_id,author_id,page,x,y,note,deleted_at)
        VALUES ('{company}','{building}','{visit_id}','{hidden}','{d}','{eng}',1,0,0,'Archived pin',now());
    """)
    access=dict(field,WorkspaceAuth__PinsEnabled="true")
    def refused(cfg):
        proc,_=launch(cfg); assert proc.wait(12)!=0
    refused(access)
    psql("""
      GRANT SELECT(company_id,building_id,id,revision,page_count) ON public.drawing_revisions TO inspector_runtime;
      GRANT SELECT(company_id,building_id,inspection_id,id,drawing_revision_id,author_id,page,x,y,note,version,deleted_at),
            INSERT(company_id,building_id,inspection_id,id,drawing_revision_id,author_id,page,x,y,note)
        ON public.observations TO inspector_runtime;
    """)
    refused(field)  # the narrower visit process cannot silently gain pin privileges
    psql("GRANT SELECT(file_key) ON drawing_revisions TO inspector_runtime;")
    refused(access)
    psql("REVOKE SELECT(file_key) ON drawing_revisions FROM inspector_runtime;")
    psql("GRANT UPDATE(note) ON observations TO inspector_runtime;")
    refused(access)
    psql("REVOKE UPDATE(note) ON observations FROM inspector_runtime;")
    proc,addr=launch(access)
    eventually(lambda:request(addr,"/health/ready")[0]==200)
    def expect(code,path,who=None,body=None):
        status,data,hs=request(addr,path,who,body)
        assert status==code,(code,status,path)
        assert "no-store" in hs.get("Cache-Control","")
        return data
    actor=token("engineer-opaque",scope="inspector.pins"); admin=token("admin-opaque",scope="inspector.pins")
    other=token("other-opaque",scope="inspector.pins")
    expect(401,drawings); expect(403,drawings,token("engineer-opaque",scope="inspector.visits"))
    expect(404,drawings,other); expect(404,drawings.replace(project,other_project),actor)
    assert expect(200,drawings,actor)=={"items":[{"id":d,"revision":"A-01","pageCount":3}],"nextAfter":None}
    assert [p["id"] for p in expect(200,pins,actor)["items"]]==[old]
    print("PASS: existing author/record backfill, narrow pin scope/column grants, drawing metadata without storage keys")
    payload={"drawingRevisionId":d,"page":3,"x":0,"y":1,"note":"  New line\nتفصيلة  "}
    path=pins+"/"+first
    for overrides in [{"page":0},{"page":4},{"x":-0.1},{"y":1.1},{"note":""},{"note":" \t\n"},
                      {"note":"x"*12001},{"note":"a\x00b"},{"authorId":eng},{"title":"Not a note field"}]:
        expect(400,path,actor,{**payload,**overrides})
    invalid=dict(payload);invalid.pop("x");expect(400,path,actor,invalid)
    expect(404,path,actor,{**payload,"drawingRevisionId":wrong_draw})
    expect(404,path.replace(project,other_project),actor,payload)
    expect(404,path.replace(building,second_building),actor,payload)
    expect(404,path,other,payload)
    assert psql("SELECT count(*) FROM observations;")=="2"
    expected={"id":first,"drawingRevisionId":d,"page":3,"x":0,"y":1,"note":payload["note"],"version":1}
    assert expect(201,path,actor,payload)==expected
    assert expect(200,path,actor,payload)==expected
    expect(409,path,actor,{**payload,"note":"Changed"}); expect(409,path,admin,payload)
    expect(409,path.replace(visit_id,second_visit),actor,payload)
    expect(409,pins+"/"+hidden,actor,dict(payload,page=1,x=0,y=0,note="Archived pin"))
    longnote=dict(payload,note="ملاحظة\n"*1150)
    with ThreadPoolExecutor(max_workers=6) as workers:
        codes=list(workers.map(lambda _:request(addr,pins+"/"+second,actor,longnote)[0],range(6)))
    assert sorted(codes)==[200]*5+[201],codes
    small=expect(200,pins+"?limit=1",actor); ids=[small["items"][0]["id"]]
    more=expect(200,pins+"?limit=2&after="+small["nextAfter"],actor)
    ids.extend(x["id"] for x in more["items"])
    assert len(set(ids))==3 and set(ids)=={old,first,second} and more["nextAfter"] is None
    assert psql(f"SELECT author_id||':'||page||':'||version FROM observations WHERE id='{first}';")==eng+":3:1"
    assert psql(f"SELECT char_length(note) FROM observations WHERE id='{second}';")==str(len(longnote["note"]))
    print("PASS: scan bounds, missing/foreign drawing, exact durable replay under contention, conflicting/deleted IDs, long Unicode-capable notes and typed readback")
    psql(f"DELETE FROM members WHERE company_id='{company}' AND user_id='{eng}';")
    expect(404,path,actor,payload); expect(404,pins,actor); expect(404,drawings,actor)
    assert {r["id"] for r in expect(200,pins,admin)["items"]}=={old,first,second}
    assert psql(f"SELECT count(*) FROM observations WHERE company_id='{company}' AND author_id='{eng}';")=="4"
    psql(f"""DO $$ BEGIN
      BEGIN
        INSERT INTO observations(company_id,building_id,inspection_id,id,drawing_revision_id,author_id,page,x,y,note)
          VALUES ('{company}','{building}','{visit_id}','{newid()}','{d}','{eng}',1,0,0,'Former member');
        RAISE EXCEPTION 'Inactive author accepted';
      EXCEPTION WHEN foreign_key_violation THEN NULL; END;
    END $$;""")
    assert psql(f"SELECT count(*) FROM inspection_authors WHERE company_id='{company}' AND user_id='{eng}';")=="1"
    assert psql("SELECT count(*) FROM observations;")=="4"
    print("PASS: membership actually removed after authorship; old JWT denied; historical observations and attributes remain; former author cannot be recorded again")
    stop(proc)

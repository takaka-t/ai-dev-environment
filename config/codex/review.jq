# What makes a review valid. The only place that decides it: codex-review uses it when a
# result is made, ai-dev-review whenever one is counted, shown or read.

def object($names): type == "object" and keys == ($names | sort);
def texts($names): [.[$names[]]] | all(type == "string");

# The verdict of a result that follows review-schema.json completely, otherwise empty. A
# "pass" that lists a critical or major finding is none. $old: from before findings had a
# category.
def verdict($old):
    select(object(["verdict", "summary", "scope_reviewed", "limitations", "findings", "previous_findings"])
        and texts(["summary", "scope_reviewed", "limitations"])
        and (.verdict | IN("pass", "changes_required", "blocked"))
        and (.findings | type == "array")
        and all(.findings[];
            (object(["id", "category", "severity", "location", "issue", "evidence", "recommendation"])
                and (.category | IN("requirement", "bug", "security", "suggestion"))
             or $old and object(["id", "severity", "location", "issue", "evidence", "recommendation"]))
            and texts(["id", "location", "issue", "evidence", "recommendation"])
            and (.severity | IN("critical", "major", "minor", "nit")))
        and (.previous_findings | type == "array")
        and all(.previous_findings[];
            object(["id", "status", "comment"]) and texts(["id", "comment"])
            and (.status | IN("resolved", "unresolved", "partial"))))
    | if .verdict == "pass" and any(.findings[]; .severity | IN("critical", "major")) then "changes_required" else .verdict end;

def judged(f): (try [f][0] catch null) as $v
    | if $v then {state: (if $v == "pass" then "passed" else $v end), review: (.review | .verdict = $v)} else {state: "failed"} end;

# A record (a list of what the file holds): {state, review}. "open": not ended. $request is
# the hash of the request as it is now.
def record($request): if length == 1 and (.[0] | type) == "object" then .[0] else {} end
    | if .state != "ended" then {state: "open"}
      else judged(select(.exit == 0 and (.started | fromdate) <= (.ended | fromdate)
          and ($request | test("^[0-9a-f]{64}$")) and .request == $request
          and if .request_only == true then has("content") and .content == null
              else .request_only == false and (.content | test("^([0-9a-f]{40}|[0-9a-f]{64})$")) end)
          | .review | verdict(false)) end;
# A review from before there were records, by its result and exit status. Nothing says what
# it was about, so it is only history: a state of its own, and no result that counts.
def old($exit): {review: (if length == 1 then .[0] else null end)}
    | judged(select($exit == "0") | .review | verdict(true)) | {state: (if .state == "failed" then .state else "old-" + .state end)};

#!/bin/bash
# SWE-Bench-ProMax V2.1 Round-2 additive black-box check: apache__devlake-8877 (Go)
# Runs 100% offline with a self-contained in-memory dal.Dal + plugin.SubTaskContext (no E2E_DB_URL,
# no generated mocks/core/context dependency):
# Narrowed (SOP v2.2 Stage 5): TestPromaxR2ConvertIncidentsAssigneeDomainId: ConvertIncidents produces didgen domain ID
#    "rootly:User:1:u1" matching base repo AGENTS.md:124 & official snapshot issue_assignees.csv
set -euo pipefail
cd /testbed

for extra in /usr/local/go/bin /go/bin "$HOME/go/bin" "$HOME/.cargo/bin" /usr/local/cargo/bin /opt/conda/bin "$HOME/.local/bin" /opt/poetry/bin /opt/venv/bin /testbed/.venv/bin; do
    [ -d "$extra" ] && export PATH="$extra:$PATH"
done
export GOPROXY=off
export GOSUMDB=off

TEST_FILE="backend/plugins/rootly/tasks/promax_r2_audit_test.go"
if [ -e "/testbed/$TEST_FILE" ]; then echo "Refusing to overwrite existing $TEST_FILE" >&2; exit 2; fi
trap 'rm -f "/testbed/$TEST_FILE"' EXIT

cat > "/testbed/$TEST_FILE" <<'EOF_GO'
package tasks_test

import (
	gocontext "context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"reflect"
	"strings"
	"sync"
	"testing"

	"github.com/apache/incubator-devlake/core/config"
	"github.com/apache/incubator-devlake/core/dal"
	"github.com/apache/incubator-devlake/core/errors"
	"github.com/apache/incubator-devlake/core/log"
	coreModels "github.com/apache/incubator-devlake/core/models"
	"github.com/apache/incubator-devlake/core/models/domainlayer/ticket"
	"github.com/apache/incubator-devlake/core/plugin"
	"github.com/apache/incubator-devlake/helpers/pluginhelper/api"
	"github.com/apache/incubator-devlake/impls/dalgorm"
	"github.com/apache/incubator-devlake/impls/logruslog"
	"github.com/apache/incubator-devlake/plugins/rootly/impl"
	"github.com/apache/incubator-devlake/plugins/rootly/models"
	"github.com/apache/incubator-devlake/plugins/rootly/tasks"
	"github.com/sirupsen/logrus"
	"github.com/spf13/viper"
	"github.com/stretchr/testify/require"
	"gorm.io/gorm"
	"gorm.io/gorm/schema"
)

func init() {
	_ = plugin.RegisterPlugin("rootly", impl.Rootly{})
}

type promaxMemDal struct {
	dal.Dal
	mu     sync.Mutex
	tables map[string][]reflect.Value
	nextId uint64
}

func newPromaxMemDal() *promaxMemDal {
	return &promaxMemDal{tables: make(map[string][]reflect.Value)}
}

var promaxSchemas sync.Map

func promaxSchema(model interface{}) *schema.Schema {
	return errors.Must1(schema.Parse(model, &promaxSchemas, schema.NamingStrategy{}))
}

func promaxTable(model interface{}, clauses []dal.Clause) string {
	for _, clause := range clauses {
		if clause.Type == dal.FromClause {
			if table, ok := clause.Data.(string); ok {
				fields := strings.Fields(table)
				if len(fields) > 0 {
					return fields[0]
				}
				return table
			}
			if tabler, ok := clause.Data.(dal.Tabler); ok {
				return tabler.TableName()
			}
		}
	}
	if model == nil {
		return ""
	}
	return promaxSchema(model).Table
}

func promaxMatch(row reflect.Value, clauses []dal.Clause) bool {
	s := promaxSchema(row.Interface())
	for _, clause := range clauses {
		if clause.Type != dal.WhereClause {
			continue
		}
		where, ok := clause.Data.(dal.DalClause)
		if !ok {
			continue
		}
		expr := strings.ReplaceAll(where.Expr, " and ", " AND ")
		parts := strings.Split(expr, " AND ")
		paramIdx := 0
		for _, cond := range parts {
			cond = strings.TrimSpace(cond)
			if !strings.Contains(cond, "= ?") {
				continue
			}
			col := strings.TrimSpace(strings.TrimSuffix(cond, "= ?"))
			if dot := strings.LastIndex(col, "."); dot >= 0 {
				col = col[dot+1:]
			}
			col = strings.Trim(col, "`\"")
			f := s.LookUpField(col)
			if f == nil || paramIdx >= len(where.Params) {
				paramIdx++
				continue
			}
			val := f.ReflectValueOf(gocontext.Background(), row.Elem()).Interface()
			if fmt.Sprint(val) != fmt.Sprint(where.Params[paramIdx]) {
				return false
			}
			paramIdx++
		}
	}
	return true
}

func (d *promaxMemDal) find(model interface{}, clauses []dal.Clause) []reflect.Value {
	d.mu.Lock()
	defer d.mu.Unlock()
	var rows []reflect.Value
	for _, row := range d.tables[promaxTable(model, clauses)] {
		if promaxMatch(row, clauses) {
			rows = append(rows, row)
		}
	}
	return rows
}

func promaxKey(row reflect.Value) string {
	var parts []string
	for _, f := range promaxSchema(row.Interface()).PrimaryFields {
		parts = append(parts, fmt.Sprint(f.ReflectValueOf(gocontext.Background(), row.Elem()).Interface()))
	}
	return strings.Join(parts, ":")
}

func (d *promaxMemDal) save(entity interface{}, clauses []dal.Clause) errors.Error {
	d.mu.Lock()
	defer d.mu.Unlock()
	v := reflect.ValueOf(entity)
	if v.Kind() != reflect.Slice {
		v = reflect.Append(reflect.MakeSlice(reflect.SliceOf(v.Type()), 0, 1), v)
	}
	for i := 0; i < v.Len(); i++ {
		row := v.Index(i)
		if row.Kind() != reflect.Ptr {
			p := reflect.New(row.Type())
			p.Elem().Set(row)
			row = p
		}
		table := promaxTable(row.Interface(), clauses)
		if rawData, ok := row.Interface().(*api.RawData); ok {
			d.nextId++
			rawData.ID = d.nextId
			d.tables[table] = append(d.tables[table], row)
			continue
		}
		replaced := false
		k := promaxKey(row)
		for j, existing := range d.tables[table] {
			if k != "" && promaxKey(existing) == k {
				d.tables[table][j] = row
				replaced = true
				break
			}
		}
		if !replaced {
			d.tables[table] = append(d.tables[table], row)
		}
	}
	return nil
}

func (d *promaxMemDal) Dialect() string                                     { return "sqlite" }
func (d *promaxMemDal) AutoMigrate(interface{}, ...dal.Clause) errors.Error { return nil }
func (d *promaxMemDal) HasTable(interface{}) bool                           { return true }
func (d *promaxMemDal) IsErrorNotFound(err error) bool                      { return errors.Is(err, gorm.ErrRecordNotFound) }
func (d *promaxMemDal) GetPrimaryKeyFields(t reflect.Type) []reflect.StructField {
	return (&dalgorm.Dalgorm{}).GetPrimaryKeyFields(t)
}
func (d *promaxMemDal) Create(entity interface{}, clauses ...dal.Clause) errors.Error {
	return d.save(entity, clauses)
}
func (d *promaxMemDal) CreateOrUpdate(entity interface{}, clauses ...dal.Clause) errors.Error {
	return d.save(entity, clauses)
}
func (d *promaxMemDal) CreateIfNotExist(entity interface{}, clauses ...dal.Clause) errors.Error {
	return d.save(entity, clauses)
}
func (d *promaxMemDal) Update(entity interface{}, clauses ...dal.Clause) errors.Error {
	return d.save(entity, clauses)
}
func (d *promaxMemDal) First(dst interface{}, clauses ...dal.Clause) errors.Error {
	rows := d.find(dst, clauses)
	if len(rows) == 0 {
		return errors.NotFound.WrapRaw(gorm.ErrRecordNotFound)
	}
	reflect.ValueOf(dst).Elem().Set(rows[0].Elem())
	return nil
}
func (d *promaxMemDal) All(dst interface{}, clauses ...dal.Clause) errors.Error {
	slice := reflect.ValueOf(dst).Elem()
	elemType := slice.Type().Elem()
	modelType := elemType
	if modelType.Kind() == reflect.Ptr {
		modelType = modelType.Elem()
	}
	for _, row := range d.find(reflect.New(modelType).Interface(), clauses) {
		if elemType.Kind() == reflect.Ptr {
			slice.Set(reflect.Append(slice, row))
		} else {
			slice.Set(reflect.Append(slice, row.Elem()))
		}
	}
	return nil
}
func (d *promaxMemDal) Count(clauses ...dal.Clause) (int64, errors.Error) {
	return int64(len(d.find(nil, clauses))), nil
}
func (d *promaxMemDal) Delete(entity interface{}, clauses ...dal.Clause) errors.Error {
	table := promaxTable(entity, clauses)
	d.mu.Lock()
	defer d.mu.Unlock()
	var rest []reflect.Value
	for _, row := range d.tables[table] {
		if !promaxMatch(row, clauses) {
			rest = append(rest, row)
		}
	}
	d.tables[table] = rest
	return nil
}

type promaxMemRows struct {
	dal.Rows
	rows []reflect.Value
	pos  int
}

func (r *promaxMemRows) Next() bool   { r.pos++; return r.pos <= len(r.rows) }
func (r *promaxMemRows) Close() error { return nil }

func (d *promaxMemDal) Cursor(clauses ...dal.Clause) (dal.Rows, errors.Error) {
	return &promaxMemRows{rows: d.find(nil, clauses)}, nil
}

func (d *promaxMemDal) Fetch(cursor dal.Rows, dst interface{}) errors.Error {
	rows := cursor.(*promaxMemRows)
	reflect.ValueOf(dst).Elem().Set(rows.rows[rows.pos-1].Elem())
	return nil
}

type promaxTaskCtx struct {
	plugin.TaskContext
	db         *promaxMemDal
	logger     log.Logger
	data       *tasks.RootlyTaskData
	syncPolicy *coreModels.SyncPolicy
}

type promaxSubTaskCtx struct{ *promaxTaskCtx }

func (c *promaxTaskCtx) GetDal() dal.Dal                      { return c.db }
func (c *promaxTaskCtx) GetLogger() log.Logger                { return c.logger }
func (c *promaxTaskCtx) GetConfigReader() config.ConfigReader { return viper.New() }
func (c *promaxTaskCtx) GetContext() gocontext.Context        { return gocontext.Background() }
func (c *promaxTaskCtx) GetData() interface{}                 { return c.data }
func (c *promaxTaskCtx) GetName() string                      { return "promax-r2" }
func (c *promaxTaskCtx) SetProgress(int, int)                 {}
func (c *promaxTaskCtx) IncProgress(int)                      {}
func (c *promaxTaskCtx) SyncPolicy() *coreModels.SyncPolicy   { return c.syncPolicy }
func (c *promaxSubTaskCtx) TaskContext() plugin.TaskContext   { return c.promaxTaskCtx }
func (c *promaxTaskCtx) subTaskCtx() plugin.SubTaskContext    { return &promaxSubTaskCtx{c} }
func (c *promaxTaskCtx) GetConfig(name string) string {
	return map[string]string{"API_RETRY": "1"}[name]
}

func newPromaxTaskCtx(t *testing.T, handler http.HandlerFunc) *promaxTaskCtx {
	t.Helper()
	logger := logrus.New()
	logger.SetOutput(io.Discard)
	ctx := &promaxTaskCtx{
		db:     newPromaxMemDal(),
		logger: errors.Must1(logruslog.NewDefaultLogger(logger)),
	}
	var asyncClient *api.ApiAsyncClient
	if handler != nil {
		server := httptest.NewServer(handler)
		t.Cleanup(server.Close)
		conn := &models.RootlyConnection{}
		conn.Endpoint = server.URL + "/v1/"
		conn.Token = "secret"
		apiClient, err := api.NewApiClientFromConnection(ctx.GetContext(), ctx, conn)
		require.NoError(t, err)
		asyncClient, err = api.CreateAsyncApiClient(ctx, apiClient, &api.ApiRateLimitCalculator{
			UserRateLimitPerHour: 3600 * 2000,
		})
		require.NoError(t, err)
		t.Cleanup(asyncClient.Release)
	}
	ctx.data = &tasks.RootlyTaskData{
		Options: &tasks.RootlyOptions{
			ConnectionId: 1,
			ServiceId:    "svc_01",
		},
		Client: asyncClient,
	}
	return ctx
}

func TestPromaxR2ConvertIncidentsAssigneeDomainId(t *testing.T) {
	ctx := newPromaxTaskCtx(t, func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		_ = json.NewEncoder(w).Encode(map[string]any{
			"data": []any{
				map[string]any{
					"type": "incidents",
					"id":   "inc_01",
					"attributes": map[string]any{
						"title":      "Single Incident",
						"status":     "started",
						"started_at": "2026-01-02T03:00:00Z",
						"updated_at": "2026-01-02T03:00:00Z",
						"user":       json.RawMessage(`{"data":{"type":"users","id":"u1","attributes":{"full_name":"Alice"}}}`),
					},
				},
			},
			"meta":  map[string]int{"current_page": 1, "total_pages": 1},
			"links": map[string]any{"next": nil},
		})
	})

	sub := ctx.subTaskCtx()
	require.NoError(t, tasks.CollectIncidentsMeta.EntryPoint(sub))
	require.NoError(t, tasks.ExtractIncidentsMeta.EntryPoint(sub))
	require.NoError(t, tasks.ConvertIncidentsMeta.EntryPoint(sub))

	rawAssignees := ctx.db.tables["issue_assignees"]
	require.NotEmpty(t, rawAssignees, "ConvertIncidents must emit at least one ticket.IssueAssignee row")
	assignee := rawAssignees[0].Interface().(*ticket.IssueAssignee)
	require.Equal(t, "rootly:User:1:u1", assignee.AssigneeId, "IssueAssignee.AssigneeId must use didgen domain ID format")
}
EOF_GO

set +e
(cd /testbed/backend && go test -count=1 -v ./plugins/rootly/tasks -run '^TestPromaxR2')
rc=$?
set -e
echo "PROMAX_R2_EXIT_CODE=$rc"
[ "$rc" -eq 0 ] && echo "PROMAX_R2_RESULT=PASS" || echo "PROMAX_R2_RESULT=FAIL"
exit "$rc"

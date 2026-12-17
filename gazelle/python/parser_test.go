package python

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/emirpasic/gods/sets/treeset"
	godsutils "github.com/emirpasic/gods/utils"
	"github.com/stretchr/testify/assert"
	"github.com/stretchr/testify/require"
)

func TestParseIncludePytestConftestAnnotations(t *testing.T) {
	t.Parallel()

	boolPointer := func(value bool) *bool {
		return &value
	}
	tests := []struct {
		name      string
		contents  []string
		expected  *bool
		expectErr string
	}{
		{
			name:     "all unset",
			contents: []string{"", ""},
		},
		{
			name:     "false and unset",
			contents: []string{"# gazelle:include_pytest_conftest false", ""},
			expected: boolPointer(false),
		},
		{
			name:     "true and unset",
			contents: []string{"", "# gazelle:include_pytest_conftest true"},
			expected: boolPointer(true),
		},
		{
			name: "matching false values",
			contents: []string{
				"# gazelle:include_pytest_conftest false",
				"# gazelle:include_pytest_conftest false",
				"",
			},
			expected: boolPointer(false),
		},
		{
			name: "matching true values",
			contents: []string{
				"# gazelle:include_pytest_conftest true",
				"",
				"# gazelle:include_pytest_conftest true",
			},
			expected: boolPointer(true),
		},
		{
			name: "conflicting values",
			contents: []string{
				"# gazelle:include_pytest_conftest false",
				"",
				"# gazelle:include_pytest_conftest true",
				"# gazelle:include_pytest_conftest true",
				"# gazelle:include_pytest_conftest false",
			},
			expectErr: "//pkg:tests has conflicting \"include_pytest_conftest\" annotations\n" +
				"  false: pkg/a_test.py, pkg/e_test.py\n" +
				"  true: pkg/c_test.py, pkg/d_test.py",
		},
	}

	for _, test := range tests {
		t.Run(test.name, func(t *testing.T) {
			t.Parallel()
			repoRoot := t.TempDir()
			packageDir := filepath.Join(repoRoot, "pkg")
			require.NoError(t, os.Mkdir(packageDir, 0o700))
			filenames := treeset.NewWith(godsutils.StringComparator)
			for index, contents := range test.contents {
				filename := string(rune('a'+index)) + "_test.py"
				path := filepath.Join(packageDir, filename)
				require.NoError(t, os.WriteFile(path, []byte(contents), 0o600))
				filenames.Add(filename)
			}

			parser := newPython3Parser(repoRoot, "pkg", func(string) bool { return false }, false)
			_, _, annotations, err := parser.parse(pyTestKind, "tests", filenames)
			if test.expectErr != "" {
				assert.EqualError(t, err, test.expectErr)
				return
			}

			require.NoError(t, err)
			assert.Equal(t, test.expected, annotations.includePytestConftest)
		})
	}
}

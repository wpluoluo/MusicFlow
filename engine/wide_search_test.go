package musicflow

import (
	"testing"
	"time"

	"github.com/guohuiyuan/music-lib/model"
)

// Some Kuwo nodes ignore the artistid filter and answer with a single cover
// by someone else (ARTISTID 0). That page must be re-requested, not shown as
// the artist's whole discography.
func TestKuwoArtistSongsRetriesAPageWithoutTheArtist(t *testing.T) {
	old := kuwoArtistPage
	t.Cleanup(func() { kuwoArtistPage = old })

	bogus := []model.Song{{ID: "1", Name: "哪里都是你", Artist: "队长&周杰伦",
		Extra: map[string]string{"artist_id": "0"}}}
	good := []model.Song{
		{ID: "2", Name: "烟花易冷", Artist: "周杰伦", Extra: map[string]string{"artist_id": "336"}},
		{ID: "3", Name: "稻香", Artist: "周杰伦", Extra: map[string]string{"artist_id": "336"}},
	}
	calls := 0
	kuwoArtistPage = func(artistID, name string) ([]model.Song, error) {
		calls++
		if artistID != "336" {
			t.Errorf("page asked for artist %q, want 336", artistID)
		}
		if calls == 1 {
			return bogus, nil
		}
		return good, nil
	}

	list, err := kuwoArtistSongs("336", "周杰伦")
	if err != nil {
		t.Fatalf("kuwoArtistSongs error: %v", err)
	}
	if calls != 2 {
		t.Errorf("made %d requests, want 2", calls)
	}
	if len(list) != 2 || list[0].ID != "2" {
		t.Fatalf("got %v, want the second page", list)
	}
}

// When every attempt only carries other artists' tracks there is no usable
// answer: return an empty page rather than someone else's songs.
func TestKuwoArtistSongsGivesUpAfterRepeatedForeignPages(t *testing.T) {
	old := kuwoArtistPage
	t.Cleanup(func() { kuwoArtistPage = old })

	calls := 0
	kuwoArtistPage = func(artistID, name string) ([]model.Song, error) {
		calls++
		return []model.Song{{ID: "1", Name: "哪里都是你", Artist: "队长&周杰伦",
			Extra: map[string]string{"artist_id": "0"}}}, nil
	}

	list, err := kuwoArtistSongs("336", "周杰伦")
	if err != nil {
		t.Fatalf("kuwoArtistSongs error: %v", err)
	}
	if len(list) != 0 {
		t.Fatalf("got %v, want an empty list", list)
	}
	if calls != kuwoArtistAttempts {
		t.Errorf("made %d requests, want %d", calls, kuwoArtistAttempts)
	}
}

// A one-song artist is a final answer: no retrying.
func TestKuwoArtistSongsAcceptsAnOwnSingleTrack(t *testing.T) {
	old := kuwoArtistPage
	t.Cleanup(func() { kuwoArtistPage = old })

	calls := 0
	kuwoArtistPage = func(artistID, name string) ([]model.Song, error) {
		calls++
		return []model.Song{{ID: "1", Name: "晴天", Artist: "周杰伦",
			Extra: map[string]string{"artist_id": "336"}}}, nil
	}
	list, err := kuwoArtistSongs("336", "周杰伦")
	if err != nil || len(list) != 1 {
		t.Fatalf("got %v, %v; want the single track", list, err)
	}
	if calls != 1 {
		t.Errorf("made %d requests, want 1", calls)
	}
}

// Half of the requests for a real artist come back with no songs at all (18 of
// 20 tracks for 林俊杰), so an empty page is retried as well.
func TestKuwoArtistSongsRetriesEmptyPages(t *testing.T) {
	old := kuwoArtistPage
	t.Cleanup(func() { kuwoArtistPage = old })

	calls := 0
	kuwoArtistPage = func(artistID, name string) ([]model.Song, error) {
		calls++
		if calls == 1 {
			return nil, nil
		}
		return []model.Song{{ID: "2", Name: "江南", Artist: "林俊杰",
			Extra: map[string]string{"artist_id": "1062"}}}, nil
	}
	list, err := kuwoArtistSongs("1062", "林俊杰")
	if err != nil || len(list) != 1 || list[0].Name != "江南" {
		t.Fatalf("got %v, %v; want the second page", list, err)
	}
	if calls != 2 {
		t.Errorf("made %d requests, want 2", calls)
	}
}

// Five slow requests (6 s timeout each) would outrun the client's 25 s read
// timeout; the retry loop must stop starting attempts once its budget is gone.
func TestKuwoArtistSongsStopsAtTheTimeBudget(t *testing.T) {
	oldPage, oldBudget := kuwoArtistPage, kuwoArtistBudget
	t.Cleanup(func() { kuwoArtistPage, kuwoArtistBudget = oldPage, oldBudget })
	kuwoArtistBudget = 60 * time.Millisecond

	calls := 0
	kuwoArtistPage = func(artistID, name string) ([]model.Song, error) {
		calls++
		time.Sleep(50 * time.Millisecond)
		return nil, nil
	}

	start := time.Now()
	list, err := kuwoArtistSongs("336", "周杰伦")
	if err != nil {
		t.Fatalf("kuwoArtistSongs error: %v", err)
	}
	if len(list) != 0 {
		t.Fatalf("got %v, want an empty list", list)
	}
	if calls >= kuwoArtistAttempts {
		t.Fatalf("made %d requests, budget should have cut before %d", calls, kuwoArtistAttempts)
	}
	if elapsed := time.Since(start); elapsed > 500*time.Millisecond {
		t.Fatalf("took %v, well past the 60ms budget", elapsed)
	}
}
